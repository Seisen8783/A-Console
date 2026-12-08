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
        log_offset = log.tell()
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
        with (CACHE / "latest.log").open("rb") as log:
            log.seek(log_offset)
            tail = log.read().decode(errors="replace")[-2500:]
        raise RuntimeError("操作失败。详细原因见日志：\n" + tail)


def output(args):
    return subprocess.check_output(list(map(str, args)), stderr=subprocess.STDOUT,
                                   timeout=30).decode()


def read_record(path):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return {}


def write_record(path, data):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as pending:
        temporary = Path(pending.name)
    try:
        temporary.write_text(json.dumps(data))
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def legacy_teams():
    """Local records can identify previous users of the original bundle ID."""
    folders = [Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
               Path.home() / "Library/MobileDevice/Provisioning Profiles"]
    teams = set()
    previous = read_record(CACHE / "build.json")
    original = CONFIG["bundleID"]
    if previous.get("bundleID", original) == original:
        teams.add(previous.get("team", ""))
    for folder in folders:
        for path in folder.glob("*.mobileprovision"):
            try:
                profile = plistlib.loads(subprocess.check_output(
                    ["/usr/bin/security", "cms", "-D", "-i", str(path)],
                    stderr=subprocess.DEVNULL, timeout=10))
                app_id = profile.get("Entitlements", {}).get("application-identifier", "")
                if app_id.partition(".")[2] == original:
                    teams.update(profile.get("TeamIdentifier", []))
            except (subprocess.SubprocessError, ValueError, plistlib.InvalidFileException):
                continue
    return {team for team in teams if re.fullmatch(r"[A-Z0-9]{10}", team)}


def team_candidates():
    saved = read_record(CACHE / "signing-teams.json")
    return sorted(set(saved) | legacy_teams())


def find_team():
    candidates = team_candidates()
    if len(candidates) == 1:
        return candidates[0]
    raise RuntimeError("请在「签名与版本」选择团队，或登录 Xcode 后填写 Team ID。")


def resolve_signing(team, custom_bundle=""):
    team = team.strip().upper() or find_team()
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise RuntimeError("Team ID 应为 10 位字母或数字。")
    saved = read_record(CACHE / "signing-teams.json")
    existing = saved.get(team)
    original = CONFIG["bundleID"]
    legacy = legacy_teams()
    custom_bundle = custom_bundle.strip()
    if existing and custom_bundle and custom_bundle != existing:
        raise RuntimeError("此团队已经绑定 Bundle ID。请清空自定义值以沿用现有安装。")
    if custom_bundle and custom_bundle != original and team in legacy:
        raise RuntimeError("此团队已有原版签名记录，请沿用原版 Bundle ID。")
    bundle_id = existing or custom_bundle or (original if team in legacy else f"{original}.t{team.lower()}")
    if not re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", bundle_id):
        raise RuntimeError("Bundle ID 须为点号分隔的字母、数字或连字符。")
    if bundle_id == original and legacy and team not in legacy and existing != original:
        raise RuntimeError("本机已有其他团队的原版签名，请为当前团队使用独立 Bundle ID。")
    if any(other != team and bundle.casefold() == bundle_id.casefold() for other, bundle in saved.items()):
        raise RuntimeError("这个 Bundle ID 已绑定到本机的另一个团队。")
    return team, bundle_id


def signing_error(error):
    details = str(error).lower()
    reasons = (
        (("no accounts", "unable to log in", "session has expired", "authentication failed"),
         "请在 Xcode 的 Apple 账户设置中登录或重新验证，然后重试。"),
        (("not available", "failed to register bundle identifier", "cannot be registered"),
         "Xcode 无法注册 Bundle ID。若标识已被占用，请在「签名与版本」设置该团队的自定义 Bundle ID。"),
        (("not authorized", "permission", "not a member", "no team", "does not have access"),
         "请核对 Team ID 和该账户的设备与开发签名权限。"),
        (("no devices", "not registered", "doesn't include the currently selected device"),
         "请连接并解锁 iPhone，确认该团队能在 Xcode 注册这台设备。"),
        (("network", "internet", "could not connect", "timed out"),
         "请检查网络与 Apple 开发者服务后重试。"),
    )
    for needles, message in reasons:
        if any(needle in details for needle in needles):
            return RuntimeError(message + "\n" + str(error))
    return error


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


def generate_project(ios):
    xcodegen = shutil.which("xcodegen")
    if not xcodegen:
        raise RuntimeError("缺少 XcodeGen，请安装后重试（brew install xcodegen）。")
    run([xcodegen, "generate", "--spec", ios / "project.yml", "--project", ios])
    return ios / "AConsoleMobile.xcodeproj"


def build(team, udid=None, custom_bundle=""):
    team, bundle_id = resolve_signing(team, custom_bundle)
    if not (Path(os.environ["DEVELOPER_DIR"]) / "usr/bin/xcodebuild").is_file():
        raise RuntimeError("请先安装完整的 Xcode，并在设置中登录 Apple 账户。")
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
    generate_project(ios)
    progress("正在编译并签名最新版。若 macOS 询问钥匙串权限，请允许 Xcode 使用开发证书。")
    destination = "id=" + udid if udid else "generic/platform=iOS"
    derived = CACHE / "SigningBuilds" / team / bundle_id
    app = derived / "Build/Products/Release-iphoneos/A Console Mobile.app"
    if app.exists():
        shutil.rmtree(app)
    try:
        run(["/usr/bin/xcrun", "xcodebuild", "-project", ios / "AConsoleMobile.xcodeproj",
             "-scheme", "AConsoleMobile", "-configuration", "Release", "-sdk", "iphoneos",
             "-destination", destination, "-derivedDataPath", derived,
             "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
             "DEVELOPMENT_TEAM=" + team, "PRODUCT_BUNDLE_IDENTIFIER=" + bundle_id,
             "CODE_SIGN_STYLE=Automatic", "build"])
    except RuntimeError as error:
        raise signing_error(error)
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], timeout=30)
    profile = plistlib.loads(subprocess.check_output(
        ["/usr/bin/security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")],
        stderr=subprocess.DEVNULL, timeout=15))
    info = plistlib.loads((app / "Info.plist").read_bytes())
    entitlements = plistlib.loads(subprocess.check_output(
        ["/usr/bin/codesign", "-d", "--entitlements", ":-", str(app)],
        stderr=subprocess.DEVNULL, timeout=15))
    app_identifier = entitlements.get("application-identifier", "")
    profile_identifier = profile.get("Entitlements", {}).get("application-identifier", "")
    profile_matches = (profile_identifier == app_identifier
                       or (profile_identifier.endswith(".*") and app_identifier.startswith(profile_identifier[:-1])))
    if (info.get("CFBundleIdentifier") != bundle_id
            or team not in profile.get("TeamIdentifier", [])
            or entitlements.get("com.apple.developer.team-identifier") != team
            or app_identifier.partition(".")[2] != bundle_id
            or not profile_matches):
        raise RuntimeError("实际签名团队或 Bundle ID 与当前选择不符，已停止安装。")
    from datetime import datetime, timezone
    expiration = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
    if expiration <= datetime.now(timezone.utc):
        raise RuntimeError("签名描述文件已过期，请在 Xcode 登录 Apple ID 后重试。")
    if udid and udid not in profile.get("ProvisionedDevices", []) and not profile.get("ProvisionsAllDevices"):
        raise RuntimeError("当前签名未包含这台 iPhone，请在 Xcode 注册此设备后重试。")
    metadata = {"commit": commit, "expires": expiration.isoformat(), "team": team,
                "bundleID": bundle_id, "version": info.get("CFBundleShortVersionString"),
                "build": info.get("CFBundleVersion")}
    teams_path = CACHE / "signing-teams.json"
    teams = read_record(teams_path)
    teams[team] = bundle_id
    write_record(teams_path, teams)
    write_record(CACHE / "build.json", metadata)
    emit("built", **metadata)
    return app, metadata


def installed_apps(udid):
    with tempfile.TemporaryDirectory() as temp:
        result = Path(temp) / "apps.json"
        run(["/usr/bin/xcrun", "devicectl", "device", "info", "apps", "--device", udid,
             "--json-output", result, "--timeout", "30"], timeout=40)
        return json.loads(result.read_text())["result"]["apps"]


def install(app, udid, metadata):
    # Recheck the actual target after a lengthy build; never substitute another phone.
    if not asyncio.run(developer(udid)):
        raise RuntimeError("这台 iPhone 的开发者模式未开启，请开启后重试。")
    progress("正在安装到所选 iPhone，请保持数据线连接并解锁…")
    run(["/usr/bin/xcrun", "devicectl", "device", "install", "app", "--device", udid,
         "--timeout", "180", app], timeout=210)
    bundle_id = metadata["bundleID"]
    for item in installed_apps(udid):
        if item.get("bundleIdentifier") != bundle_id:
            continue
        checks = (("bundleShortVersion", "version"), ("bundleVersion", "build"))
        if all(item.get(key) is None or metadata[field] is None
               or str(item[key]) == str(metadata[field]) for key, field in checks):
            break
    else:
        raise RuntimeError("安装命令完成，但设备列表未确认本次构建的 App 与版本。")
    installations_path = CACHE / "installations.json"
    installations = read_record(installations_path)
    installations.setdefault(udid, {})[metadata["team"]] = bundle_id
    write_record(installations_path, installations)
    emit("installed", team=metadata["team"], bundleID=bundle_id)
    progress("安装已完成并确认。请在 iPhone 打开 A Console Mobile；若提示未受信任，在「设置 → 通用 → VPN 与设备管理」中信任开发者。")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["scan", "signing", "team-project", "read-project-team", "reveal", "prepare", "install"])
    parser.add_argument("--device", default="")
    parser.add_argument("--team", default="")
    parser.add_argument("--bundle-id", default="")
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
            if args.action in ("scan", "signing"):
                candidates = team_candidates()
                previous = read_record(CACHE / "build.json")
                selected = args.team.strip().upper()
                preferred = selected or (candidates[0] if len(candidates) == 1 else "")
                emit("signing", candidates=candidates, selected=preferred,
                     lastTeam=previous.get("team", ""),
                     previous=previous if previous.get("team") == preferred else {})
                if args.action == "scan":
                    asyncio.run(scan())
                else:
                    progress("选择签名团队，或在 Xcode 登录后填写 Team ID。签名结果以实际构建为准。")
            elif args.action == "team-project":
                source, _ = latest_source()
                emit("team-project", path=str(generate_project(source / "ios")))
            elif args.action == "read-project-team":
                project = CACHE / "source/ios/AConsoleMobile.xcodeproj"
                if not project.is_dir():
                    raise RuntimeError("请先打开签名工程，并在 Xcode 的 Signing & Capabilities 中选择团队。")
                settings = json.loads(output([
                    "/usr/bin/xcrun", "xcodebuild", "-project", project,
                    "-target", "AConsoleMobile", "-configuration", "Release",
                    "-sdk", "iphoneos", "-showBuildSettings", "-json"
                ]))
                team = next((entry["buildSettings"].get("DEVELOPMENT_TEAM", "")
                             for entry in settings if entry.get("target") == "AConsoleMobile"), "")
                if not re.fullmatch(r"[A-Z0-9]{10}", team):
                    raise RuntimeError("还未读取到 Team ID，请在签名工程中选择团队后重试。")
                emit("project-team", team=team)
            elif args.action == "reveal":
                enabled = asyncio.run(developer(args.device, reveal=True))
                progress("开发者模式已开启。" if enabled else "已显示开发者模式开关。请在 iPhone「设置 → 隐私与安全性 → 开发者模式」开启，重启后确认。")
            else:
                team, _ = resolve_signing(args.team, args.bundle_id)
                if args.action == "install":
                    asyncio.run(wait_developer(args.device))
                app, metadata = build(team, args.device if args.action == "install" else None, args.bundle_id)
                if args.action == "install":
                    install(app, args.device, metadata)
                else:
                    progress("最新版已编译并通过签名检查。连接 iPhone 后点击安装。")
            emit("done", success=True)
    except Exception as error:
        emit("error", message=str(error))
        raise SystemExit(1)


if __name__ == "__main__":
    main()
