#!/usr/bin/env python3
"""Local JSON-lines worker for the macOS iPhone setup assistant."""
import argparse
import asyncio
import contextlib
from datetime import datetime, timezone
import fcntl
import hashlib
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
import uuid
from typing import NamedTuple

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


def provisioning_profiles():
    folders = [Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
               Path.home() / "Library/MobileDevice/Provisioning Profiles"]
    for folder in folders:
        for path in folder.glob("*.mobileprovision"):
            try:
                yield plistlib.loads(subprocess.check_output(
                    ["/usr/bin/security", "cms", "-D", "-i", str(path)],
                    stderr=subprocess.DEVNULL, timeout=10))
            except (subprocess.SubprocessError, ValueError, plistlib.InvalidFileException):
                continue


def legacy_teams():
    """Local records can identify previous users of the original bundle ID."""
    teams = set()
    previous = read_record(CACHE / "build.json")
    original = CONFIG["bundleID"]
    if previous.get("bundleID", original) == original:
        teams.add(previous.get("team", ""))
    for profile in provisioning_profiles():
        app_id = profile.get("Entitlements", {}).get("application-identifier", "")
        if app_id.partition(".")[2] == original:
            teams.update(profile.get("TeamIdentifier", []))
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


class SigningChoice(NamedTuple):
    team: str
    bundle_id: str
    expires: str = ""


def local_development_identities():
    listing = output(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"])
    return set(re.findall(r'(?m)^\s*\d+\) ([A-F0-9]{40}) "(?:Apple Development|iPhone Developer):', listing))


def certificate_teams(identities):
    certificates = output(["/usr/bin/security", "find-certificate", "-a", "-c", "Apple Development", "-p"])
    teams = set()
    for certificate in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", certificates, re.S):
        result = subprocess.run(["/usr/bin/openssl", "x509", "-noout", "-fingerprint", "-sha1",
                                 "-subject", "-nameopt", "RFC2253"], input=certificate,
                                capture_output=True, text=True, timeout=10)
        fingerprint = re.search(r"(?im)^sha1 Fingerprint=([A-F0-9:]+)$", result.stdout)
        team = re.search(r"(?:=|,)OU=([A-Z0-9]{10})(?:,|$)", result.stdout, re.M)
        if fingerprint and team and fingerprint[1].replace(":", "").upper() in identities:
            teams.add(team[1])
    return teams


def automatic_signing(udid="", installed=()):
    original = CONFIG["bundleID"]
    saved = read_record(CACHE / "signing-teams.json")
    previous = read_record(CACHE / "build.json")
    history = read_record(CACHE / "installations.json").get(udid, {})
    known_bundles = {original, *saved.values(), *history.values(), previous.get("bundleID")}
    installed_bundles = {bundle for bundle in installed if bundle and
                         (bundle in known_bundles or bundle.startswith(original + "."))}
    identities = local_development_identities()
    now = datetime.now(timezone.utc)
    ready = []
    renewable = []
    device_teams = set()
    historical_owners = {bundle: team for team, bundle in history.items()}
    for profile in provisioning_profiles():
        entitlements = profile.get("Entitlements", {})
        if not entitlements.get("get-task-allow") or "iOS" not in profile.get("Platform", []):
            continue
        team = entitlements.get("com.apple.developer.team-identifier", "")
        if not re.fullmatch(r"[A-Z0-9]{10}", team) or team not in profile.get("TeamIdentifier", []):
            continue
        certificates = {hashlib.sha1(cert).hexdigest().upper() for cert in profile.get("DeveloperCertificates", [])}
        if not identities.intersection(certificates):
            continue
        covers_device = not udid or udid.upper() in {device.upper() for device in profile.get("ProvisionedDevices", [])}
        expiration = profile.get("ExpirationDate")
        if not isinstance(expiration, datetime):
            continue
        expiration = expiration.replace(tzinfo=timezone.utc)
        if udid and covers_device and expiration > now:
            device_teams.add(team)
        bundle = entitlements.get("application-identifier", "").partition(".")[2]
        if not bundle or "*" in bundle or (bundle not in known_bundles and not bundle.startswith(original + ".")):
            continue
        if installed_bundles and bundle not in installed_bundles:
            continue
        if historical_owners.get(bundle, team) != team:
            continue
        if covers_device and expiration > now and profile.get("UUID"):
            ready.append(SigningChoice(team, bundle, expiration.isoformat()))
        elif bundle in installed_bundles or covers_device:
            renewable.append(SigningChoice(team, bundle))

    owners = {}
    for choice in ready + renewable:
        owners.setdefault(choice.bundle_id, set()).add(choice.team)
    ready = [choice for choice in ready if len(owners[choice.bundle_id]) == 1]
    renewable = {choice for choice in renewable if len(owners[choice.bundle_id]) == 1}
    if ready:
        # Device history takes precedence over defaults saved for other phones.
        return max(ready, key=lambda choice: (
            history.get(choice.team) == choice.bundle_id,
            saved.get(choice.team) == choice.bundle_id,
            not udid and previous.get("bundleID") == choice.bundle_id,
            choice.expires, choice.team, choice.bundle_id,
        ))
    previous_installs = {choice for choice in renewable if history.get(choice.team) == choice.bundle_id}
    if len(previous_installs) == 1:
        return previous_installs.pop()
    if len(renewable) == 1:
        return renewable.pop()
    if installed_bundles:
        raise RuntimeError("找到了手机上已有的 A Console，但本机无法确定它的开发签名。请在 Xcode 登录原签名使用的 Apple 账户后重试。")
    teams = device_teams or (certificate_teams(identities) if identities else set())
    if len(teams) == 1:
        return SigningChoice(*resolve_signing(teams.pop()))
    raise RuntimeError("本机没有能为此设备自动确认的开发签名。请在 Xcode 登录 Apple 账户并检查开发证书和设备注册，然后重新检查签名。")


def signing_error(error):
    details = str(error).lower()
    reasons = (
        (("no account", "unable to log in", "session has expired", "authentication failed"),
         "请在 Xcode 的 Apple 账户设置中登录或重新验证，然后重试。"),
        (("not available", "failed to register bundle identifier", "cannot be registered"),
         "Xcode 无法注册 Bundle ID。请核对该 Apple 账户是否有这个 App 标识的开发权限。"),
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


async def export_pairing(udid, destination):
    if destination is None or destination.suffix.lower() != ".mobiledevicepairing":
        raise RuntimeError("请选择以 .mobiledevicepairing 结尾的保存位置。")

    progress("正在连接所选 iPhone。请保持手机解锁，并在提示时信任这台 Mac。")
    try:
        client = await connect(udid)
    except Exception:
        raise RuntimeError("无法连接所选 iPhone。请检查数据线、解锁手机并信任这台 Mac。") from None

    try:
        if client.all_values.get("DeviceClass") != "iPhone":
            raise RuntimeError("所选设备不是 iPhone。")
        version = re.fullmatch(r"(\d+)(?:\.(\d+))?(?:\.\d+)*", client.product_version)
        if version is None:
            raise RuntimeError("无法识别所选 iPhone 的系统版本。")
        # Newer versions use Remote Pairing for A Console Mobile's on-device connection.
        remote = (int(version[1]), int(version[2] or 0)) >= (26, 4)
        record = client.pair_record
    finally:
        await client.close()

    with tempfile.TemporaryDirectory(prefix=".aconsole-pairing-", dir=destination.parent) as directory:
        pending = Path(directory) / "device.mobiledevicepairing"
        if remote:
            helper = ROOT / "bin/ac_bridge_cli"
            if not helper.is_file():
                raise RuntimeError("安装助手缺少 Remote Pairing 工具，请重新安装助手。")
            progress("正在生成 Remote Pairing 文件。请保持 USB 连接，并在 iPhone 上确认配对提示。")
            try:
                run([helper, "pair-remote", udid, pending, uuid.uuid4().hex], timeout=130)
            except RuntimeError:
                raise RuntimeError("Remote Pairing 未完成。请保持 iPhone 解锁，确认配对提示后重试。详细原因见日志。") from None
        else:
            required = ("HostID", "SystemBUID", "HostCertificate", "HostPrivateKey", "RootCertificate", "DeviceCertificate")
            if not record or not all(record.get(key) for key in required):
                raise RuntimeError("USB 配对记录不完整，请确认 iPhone 已信任这台 Mac。")
            pending.write_bytes(plistlib.dumps(record))
        pending.chmod(0o600)
        pending.replace(destination)

    progress("已导出所选 iPhone 的配对文件。可以在这台 iPhone 的 A Console 设置中导入。")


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
    if not (Path(os.environ["DEVELOPER_DIR"]) / "usr/bin/xcodebuild").is_file():
        raise RuntimeError("请先安装完整的 Xcode，并在设置中登录 Apple 账户。")
    if team or custom_bundle:
        choice = SigningChoice(*resolve_signing(team, custom_bundle))
    else:
        installed = [app.get("bundleIdentifier") for app in installed_apps(udid)] if udid else []
        choice = automatic_signing(udid or "", installed)
        progress(f"已自动匹配签名团队 {choice.team}，Bundle ID 为 {choice.bundle_id}。")
    team, bundle_id = choice.team, choice.bundle_id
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
    # Xcode-managed profiles require automatic signing, including when already cached.
    signing_updates = [] if choice.expires else ["-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration"]
    try:
        run(["/usr/bin/xcrun", "xcodebuild", "-project", ios / "AConsoleMobile.xcodeproj",
             "-scheme", "AConsoleMobile", "-configuration", "Release", "-sdk", "iphoneos",
             "-destination", destination, "-derivedDataPath", derived,
             "CODE_SIGN_STYLE=Automatic", *signing_updates,
             "DEVELOPMENT_TEAM=" + team, "PRODUCT_BUNDLE_IDENTIFIER=" + bundle_id,
             "build"])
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
    expiration = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
    if expiration <= datetime.now(timezone.utc):
        raise RuntimeError("签名描述文件已过期，请在 Xcode 登录 Apple ID 后重试。")
    if udid and udid.upper() not in {device.upper() for device in profile.get("ProvisionedDevices", [])} and not profile.get("ProvisionsAllDevices"):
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


def load_pairing_file(path):
    if not path:
        raise RuntimeError("请先选择配对文件。")
    path = Path(path).expanduser()
    if not path.is_file():
        raise RuntimeError("找不到所选配对文件，请重新选择。")
    limit = 1024 * 1024
    try:
        with path.open("rb") as source:
            data = source.read(limit + 1)
    except OSError:
        raise RuntimeError("无法读取所选配对文件，请检查文件访问权限。") from None
    if not data or len(data) > limit:
        raise RuntimeError("配对文件大小异常，已停止导入。")
    try:
        record = plistlib.loads(data)
        if not isinstance(record, dict):
            raise ValueError()
        if "private_key" in record or "public_key" in record:
            from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
            private = Ed25519PrivateKey.from_private_bytes(record["private_key"])
            identifier = record.get("identifier")
            if (private.public_key().public_bytes_raw() != record["public_key"]
                    or not isinstance(identifier, str) or not identifier.strip()):
                raise ValueError()
        else:
            required = ("HostID", "SystemBUID", "HostCertificate", "HostPrivateKey", "RootCertificate", "DeviceCertificate")
            if not all(isinstance(record.get(key), (str, bytes)) and record[key] for key in required):
                raise ValueError()
    except Exception:
        raise RuntimeError("配对文件格式或密钥校验失败，请选择有效的配对文件。") from None
    return data


async def stage_pairing(afc, data):
    destination = "/Documents/device.mobiledevicepairing"
    if await afc.exists(destination):
        if await afc.get_file_contents(destination) == data:
            return
        raise RuntimeError("手机里已有另一份待导入的配对文件。请先打开手机上的 A Console 处理。")
    staged = "/Documents/.pairing-import-" + uuid.uuid4().hex
    try:
        await afc.set_file_contents(staged, data)
        if await afc.get_file_contents(staged) != data:
            raise RuntimeError("手机文件回读校验失败，未完成导入。")
        await afc.rename(staged, destination)
    finally:
        if await afc.exists(staged):
            await afc.rm_single(staged)


def pairing_bundle(udid, team):
    known = read_record(CACHE / "installations.json").get(udid, {})
    original = CONFIG["bundleID"]
    eligible = {original, *known.values(), *read_record(CACHE / "signing-teams.json").values()}
    present = {bundle for app in installed_apps(udid) if (bundle := app.get("bundleIdentifier"))
               and (bundle in eligible or bundle.startswith(original + "."))}
    team = team.strip().upper()
    if team in known:
        bundle_id = known[team]
        if bundle_id in present:
            return bundle_id
        raise RuntimeError("手机上未找到所选团队的 App，请先安装。")
    if len(present) == 1 and not team:
        return next(iter(present))
    if present == {original} and team in legacy_teams():
        return original
    if present and not team:
        try:
            choice = automatic_signing(udid, present)
        except RuntimeError:
            pass
        else:
            if choice.bundle_id in present:
                return choice.bundle_id
    raise RuntimeError("无法确定配对文件的目标 App。请先为所选 iPhone 安装 A Console。")


async def transfer_pairing(udid, data, team):
    from pymobiledevice3.services.house_arrest import HouseArrestService
    progress("正在将配对文件传入所选 iPhone，请保持手机解锁和 USB 连接。")
    bundle_id = pairing_bundle(udid, team)
    client = await connect(udid)
    try:
        async with await HouseArrestService.create(client, bundle_id, documents_only=False) as afc:
            await asyncio.wait_for(stage_pairing(afc, data), timeout=40)
    finally:
        await client.close()
    progress("配对文件已传入并通过回读校验。请结束当前回放，完全退出并重新打开手机上的 A Console，App 会自动导入配对文件。")


async def import_pairing(udid, path, team=""):
    await transfer_pairing(udid, load_pairing_file(path), team)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["scan", "signing", "team-project", "read-project-team", "reveal", "prepare", "install", "export-pairing", "import-pairing"])
    parser.add_argument("--device", default="")
    parser.add_argument("--team", default="")
    parser.add_argument("--bundle-id", default="")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--pairing-file", type=Path)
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
            if args.action in ("reveal", "install", "export-pairing", "import-pairing") and not args.device.strip():
                raise RuntimeError("请先选择通过 USB 连接的 iPhone。")
            if args.action == "scan":
                asyncio.run(scan())
            elif args.action == "export-pairing":
                asyncio.run(export_pairing(args.device, args.output))
            elif args.action == "import-pairing":
                asyncio.run(asyncio.wait_for(import_pairing(args.device, args.pairing_file, args.team), timeout=90))
            elif args.action == "signing":
                choice = automatic_signing(args.device)
                emit("signing", team=choice.team, bundleID=choice.bundle_id, expires=choice.expires)
                progress("已自动匹配签名团队。" if choice.expires else "已识别签名团队，构建时将由 Xcode 更新签名描述文件。")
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
                if args.action == "install":
                    asyncio.run(wait_developer(args.device))
                app, metadata = build(args.team, args.device if args.action == "install" else None, args.bundle_id)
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
