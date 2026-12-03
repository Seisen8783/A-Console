#!/usr/bin/env python3
"""Local JSON-lines worker for the macOS iPhone setup assistant."""
import argparse
import asyncio
import contextlib
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
CONFIG = json.loads((ROOT / "config.json").read_text())
CACHE = Path.home() / "Library/Application Support/A Console Mobile Setup"
ACTIVE = None


def emit(kind, **data):
    print(json.dumps({"type": kind, **data}, ensure_ascii=False), flush=True)


def progress(message):
    emit("progress", message=message)


def stop(signum, frame):
    if ACTIVE is not None and ACTIVE.poll() is None:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(ACTIVE.pid, signal.SIGTERM)
    raise SystemExit(130)


def run(args, cwd=None, timeout=1800):
    """Stream build output to a private log, bound runtime, reap children on cancel."""
    global ACTIVE
    CACHE.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (CACHE / "latest.log").open("a") as log:
        log.write("\n$ " + " ".join(map(str, args)) + "\n")
        log.flush()
        ACTIVE = subprocess.Popen(list(map(str, args)), cwd=cwd, stdout=log,
                                  stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = ACTIVE.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(ACTIVE.pid, signal.SIGTERM)
            try:
                ACTIVE.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(ACTIVE.pid, signal.SIGKILL)
                ACTIVE.wait()
            raise RuntimeError("操作超时，请查看日志后重试。")
        finally:
            ACTIVE = None
    if code:
        tail = (CACHE / "latest.log").read_text(errors="replace")[-2500:]
        raise RuntimeError("操作失败。详细原因见日志：\n" + tail)


def output(args):
    return subprocess.check_output(list(map(str, args)), stderr=subprocess.STDOUT,
                                   timeout=30).decode()


def find_team():
    """The certificate's common-name suffix is not the provisioning team ID."""
    folders = [Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
               Path.home() / "Library/MobileDevice/Provisioning Profiles"]
    teams = set()
    for folder in folders:
        for path in folder.glob("*.mobileprovision"):
            try:
                profile = plistlib.loads(subprocess.check_output(
                    ["/usr/bin/security", "cms", "-D", "-i", str(path)],
                    stderr=subprocess.DEVNULL, timeout=10))
                app_id = profile.get("Entitlements", {}).get("application-identifier", "")
                if app_id.endswith("." + CONFIG["bundleID"]):
                    teams.update(profile.get("TeamIdentifier", []))
            except (subprocess.SubprocessError, ValueError):
                continue
    if len(teams) == 1:
        return next(iter(teams))
    raise RuntimeError("请填写 Xcode 的 Team ID；可在 Xcode → Settings → Accounts 中查看。")


async def connect(udid):
    from pymobiledevice3.lockdown import create_using_usbmux
    return await asyncio.wait_for(create_using_usbmux(
        serial=udid, connection_type="USB", pair_timeout=15), timeout=25)


async def scan():
    from pymobiledevice3.usbmux import list_devices
    devices = []
    for device in await asyncio.wait_for(list_devices(), timeout=10):
        if device.connection_type != "USB":
            continue
        item = {"id": device.serial, "name": "iPhone（请解锁并信任电脑）", "developer": None}
        client = None
        try:
            client = await connect(device.serial)
            item["name"] = await client.get_value(key="DeviceName")
            item["version"] = await client.get_value(key="ProductVersion")
            item["developer"] = bool(await client.get_developer_mode_status())
        except Exception:
            item["hint"] = "请解锁 iPhone，并在手机上点「信任此电脑」后刷新。"
        finally:
            if client:
                await client.close()
        devices.append(item)
    emit("devices", devices=devices)


async def developer(udid, reveal=False):
    client = await connect(udid)
    try:
        enabled = bool(await client.get_developer_mode_status())
        if not enabled and reveal:
            from pymobiledevice3.services.amfi import AmfiService
            await AmfiService(client).reveal_developer_mode_option_in_ui()
        return enabled
    finally:
        await client.close()


async def wait_developer(udid):
    if await developer(udid, reveal=True):
        progress("开发者模式已开启。")
        return
    progress("请在 iPhone 打开：设置 → 隐私与安全性 → 开发者模式。按提示重启、解锁并确认开启；工具会等待同一台手机重新连接。")
    deadline = asyncio.get_running_loop().time() + 600
    while asyncio.get_running_loop().time() < deadline:
        await asyncio.sleep(5)
        try:
            if await developer(udid):
                progress("已确认开发者模式开启，继续安装。")
                return
        except Exception:
            pass  # The same UDID must reconnect after the user restarts it.
    raise RuntimeError("等待开发者模式超时。完成手机上的确认后，点击安装重试。")


def latest_source():
    progress("正在检查手机端最新源码（" + CONFIG["sourceRef"] + "）…")
    cache_source = CACHE / "source"
    # Stage first, so a failed fetch cannot turn an old cache into 'latest'.
    with tempfile.TemporaryDirectory(prefix="fetch-", dir=CACHE) as work:
        staged = Path(work) / "source"
        last_error = None
        for repo in CONFIG["repositories"]:
            try:
                if staged.exists():
                    shutil.rmtree(staged)
                run(["/usr/bin/git", "clone", "--depth", "1", "--single-branch",
                     "--branch", CONFIG["sourceRef"], "--filter=blob:none", "--sparse",
                     repo, staged], timeout=180)
                run(["/usr/bin/git", "sparse-checkout", "set", "ios"], cwd=staged, timeout=180)
                last_error = None
                break
            except RuntimeError as error:
                last_error = error
        if last_error:
            raise RuntimeError("无法取得最新版本。请检查网络后重试；没有安装旧缓存版本。\n" + str(last_error))
        commit = output(["/usr/bin/git", "-C", staged, "rev-parse", "HEAD"]).strip()
        if cache_source.exists():
            shutil.rmtree(cache_source)
        shutil.move(staged, cache_source)
    emit("version", commit=commit, ref=CONFIG["sourceRef"])
    return cache_source, commit


def build(team, udid=None):
    team = team.strip() or find_team()
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise RuntimeError("Team ID 应为 10 位大写字母或数字。")
    if not Path("/Applications/Xcode.app").exists():
        raise RuntimeError("请先安装并打开 Xcode，在 Settings → Accounts 登录 Apple ID。")
    source, commit = latest_source()
    ios = source / "ios"
    bridge_hash = output(["/usr/bin/git", "-C", source, "rev-parse", "HEAD:ios/bridge"]).strip()
    bridge = ios / "bridge/build/ACBridge.xcframework"
    bundled_bridge = ROOT / "ACBridge.xcframework"
    cached_bridge = CACHE / "bridges" / bridge_hash / "ACBridge.xcframework"
    bridge.parent.mkdir(parents=True, exist_ok=True)
    if bridge_hash == CONFIG["bridgeTree"] and bundled_bridge.exists():
        shutil.copytree(bundled_bridge, bridge)
    elif cached_bridge.exists():
        shutil.copytree(cached_bridge, bridge)
    else:
        progress("底层连接库有更新，首次编译可能需要几分钟…")
        if not shutil.which("cargo"):
            raise RuntimeError("新版连接库需要 Rust。请先安装 Rust 工具链后重试。")
        run(["/bin/bash", ios / "bridge/build-xcframework.sh"], cwd=source)
        cached_bridge.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(bridge, cached_bridge)
    xcodegen = shutil.which("xcodegen")
    if not xcodegen:
        raise RuntimeError("缺少 XcodeGen，请安装后重试（brew install xcodegen）。")
    run([xcodegen, "generate", "--spec", ios / "project.yml", "--project", ios])
    progress("正在编译并签名最新版。若 macOS 询问钥匙串权限，请允许 Xcode 使用开发证书。")
    destination = "id=" + udid if udid else "generic/platform=iOS"
    run(["/usr/bin/xcrun", "xcodebuild", "-project", ios / "AConsoleMobile.xcodeproj",
         "-scheme", "AConsoleMobile", "-configuration", "Release", "-sdk", "iphoneos",
         "-destination", destination, "-derivedDataPath", CACHE / "DerivedData",
         "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
         "DEVELOPMENT_TEAM=" + team, "CODE_SIGN_STYLE=Automatic", "build"])
    app = CACHE / "DerivedData/Build/Products/Release-iphoneos/A Console Mobile.app"
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], timeout=30)
    profile = plistlib.loads(subprocess.check_output(
        ["/usr/bin/security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")],
        stderr=subprocess.DEVNULL, timeout=15))
    from datetime import datetime, timezone
    expiration = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
    if expiration <= datetime.now(timezone.utc):
        raise RuntimeError("签名描述文件已过期，请在 Xcode 登录 Apple ID 后重试。")
    if udid and udid not in profile.get("ProvisionedDevices", []) and not profile.get("ProvisionsAllDevices"):
        raise RuntimeError("当前签名未包含这台 iPhone，请在 Xcode 注册此设备后重试。")
    metadata = {"commit": commit, "expires": expiration.isoformat(), "team": team}
    (CACHE / "build.json").write_text(json.dumps(metadata))
    emit("built", **metadata)
    return app


def install(app, udid):
    # Recheck the actual target after a lengthy build; never substitute another phone.
    if not asyncio.run(developer(udid)):
        raise RuntimeError("这台 iPhone 的开发者模式未开启，请开启后重试。")
    progress("正在安装到所选 iPhone，请保持数据线连接并解锁…")
    run(["/usr/bin/xcrun", "devicectl", "device", "install", "app", "--device", udid,
         "--timeout", "180", app], timeout=210)
    with tempfile.TemporaryDirectory() as temp:
        result = Path(temp) / "apps.json"
        run(["/usr/bin/xcrun", "devicectl", "device", "info", "apps", "--device", udid,
             "--json-output", result, "--timeout", "30"], timeout=40)
        apps = json.loads(result.read_text()).get("result", {}).get("apps", [])
        if not any(item.get("bundleIdentifier") == CONFIG["bundleID"] for item in apps):
            raise RuntimeError("安装命令完成，但未能在设备应用列表确认手机端，请查看日志。")
    progress("安装已完成并确认。请在 iPhone 打开 A Console Mobile；若提示未受信任，在「设置 → 通用 → VPN 与设备管理」中信任开发者。")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["scan", "reveal", "prepare", "install"])
    parser.add_argument("--device", default="")
    parser.add_argument("--team", default="")
    args = parser.parse_args()
    os.umask(0o077)
    CACHE.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.environ["PATH"] = str(ROOT / "bin") + ":/opt/homebrew/bin:/usr/local/bin:" + str(Path.home() / ".cargo/bin") + ":" + os.environ.get("PATH", "")
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        with (CACHE / ".lock").open("w") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise RuntimeError("另一个安装任务正在进行，请先等待它完成。")
            if args.action in ("reveal", "install") and not args.device:
                raise RuntimeError("请先选择通过 USB 连接的 iPhone。")
            if args.action == "scan":
                asyncio.run(scan())
            elif args.action == "reveal":
                enabled = asyncio.run(developer(args.device, reveal=True))
                progress("开发者模式已开启。" if enabled else "已显示开发者模式开关。请在 iPhone「设置 → 隐私与安全性 → 开发者模式」开启，重启后确认。")
            else:
                if args.action == "install":
                    asyncio.run(wait_developer(args.device))
                app = build(args.team, args.device if args.action == "install" else None)
                if args.action == "install":
                    install(app, args.device)
                else:
                    progress("最新版已编译并通过签名检查。连接 iPhone 后点击安装。")
            emit("done", success=True)
    except Exception as error:
        emit("error", message=str(error))
        raise SystemExit(1)


if __name__ == "__main__":
    main()
