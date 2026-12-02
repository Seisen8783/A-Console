#!/usr/bin/env python3
"""Standalone helper to export an iPhone pairing file and optional DDI archive for A Console Mobile.

Run via uvx (no global install needed):
  uvx --from pymobiledevice3==11.61.0 --python 3.14 python ios/tools/export_pairing.py --export-ddi
"""

from __future__ import annotations

import argparse
import asyncio
import os
from pathlib import Path
import plistlib
import sys
import zipfile


def candidate_ddi_restore_dirs(explicit_dir: Path | None = None) -> list[Path]:
    candidates: list[Path] = []
    if explicit_dir is not None:
        candidates.append(explicit_dir.expanduser())
    configured = os.environ.get("A_CONSOLE_DDI_RESTORE_DIR")
    if configured:
        candidates.append(Path(configured).expanduser())
    if sys.platform == "darwin":
        for library in (Path.home() / "Library", Path("/Library")):
            candidates.append(library / "Developer/DeveloperDiskImages/iOS_DDI/Restore")
    pmd3_cache = Path.home() / ".pymobiledevice3"
    if pmd3_cache.is_dir():
        for manifest in sorted(pmd3_cache.rglob("BuildManifest.plist")):
            candidates.append(manifest.parent)
    return candidates


def validate_ddi_restore_dir(directory: Path) -> dict:
    manifest_path = directory / "BuildManifest.plist"
    if not manifest_path.is_file():
        raise FileNotFoundError(f"未找到 BuildManifest.plist: {manifest_path}")
    manifest = plistlib.loads(manifest_path.read_bytes())
    identities = manifest.get("BuildIdentities") if isinstance(manifest, dict) else None
    if not isinstance(identities, list) or not identities:
        raise ValueError(f"BuildManifest.plist 缺少有效的 BuildIdentities: {manifest_path}")
    payload_files = [
        p for p in directory.rglob("*")
        if p.is_file() and p.name != "BuildManifest.plist" and not p.name.startswith(".")
    ]
    if not payload_files:
        raise FileNotFoundError(f"DDI 目录缺少镜像负载文件: {directory}")
    return manifest


def find_valid_ddi_restore_dir(explicit_dir: Path | None = None) -> tuple[Path, dict]:
    last_error: Exception | None = None
    for directory in candidate_ddi_restore_dirs(explicit_dir):
        try:
            manifest = validate_ddi_restore_dir(directory)
            return directory.resolve(), manifest
        except Exception as exc:
            last_error = exc
    if explicit_dir is not None and last_error is not None:
        raise last_error
    raise FileNotFoundError(
        "未在本机找到可用的 iOS DDI Restore 目录（可先安装 Xcode iOS 平台支持或通过 --ddi-dir 指定）。"
    )


def package_ddi_archive(restore_dir: Path, output_zip: Path) -> Path:
    manifest = validate_ddi_restore_dir(restore_dir)
    dest = output_zip.expanduser().resolve()
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f".{dest.name}.{os.getpid()}.tmp")
    try:
        with zipfile.ZipFile(tmp, mode="w", compression=zipfile.ZIP_DEFLATED) as zf:
            for item in sorted(restore_dir.rglob("*")):
                if not item.is_file() or item.is_symlink() or item.name.startswith("."):
                    continue
                rel = item.relative_to(restore_dir).as_posix()
                zf.write(item, arcname=f"Restore/{rel}")
        os.replace(tmp, dest)
    finally:
        if tmp.exists():
            tmp.unlink(missing_ok=True)
    build_ver = manifest.get("ProductBuildVersion", "unknown")
    print(f"已导出 DDI 离线缓存压缩包（Build {build_ver}）：{dest}")
    return dest


async def export_pairing(udid: str | None, output: Path | None) -> Path:
    from pymobiledevice3 import usbmux
    from pymobiledevice3.lockdown import create_using_usbmux

    devices = [d for d in await usbmux.list_devices() if d.is_usb]
    if not devices:
        raise RuntimeError("未检测到 USB 连接的 iPhone，请解锁并信任此电脑。")

    target_serial = udid or devices[0].serial
    async with await asyncio.wait_for(
        create_using_usbmux(serial=target_serial, connection_type="USB", pair_timeout=25),
        timeout=35,
    ) as lockdown:
        if lockdown.all_values.get("DeviceClass") != "iPhone":
            raise RuntimeError(f"设备 {target_serial} 不是 iPhone。")
        record = getattr(lockdown, "pair_record", None)
        if not record:
            await lockdown.fetch_pair_record()
            record = getattr(lockdown, "pair_record", None)
        if not record:
            raise RuntimeError("未找到配对记录，请解锁 iPhone 并确认「信任此电脑」。")

        await lockdown.set_enable_wifi_connections(True)
        name = (lockdown.display_name or "iphone").replace("/", "_").replace("\\", "_")
        dest = (output or Path(f"{name}.mobiledevicepairing")).expanduser().resolve()
        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = dest.with_name(f".{dest.name}.{os.getpid()}.tmp")
        try:
            tmp.write_bytes(plistlib.dumps(record))
            if sys.platform != "win32":
                os.chmod(tmp, 0o600)
            os.replace(tmp, dest)
        finally:
            if tmp.exists():
                tmp.unlink(missing_ok=True)
        print(f"已开启无线连接开关并导出配对文件：{dest}")
        print("注意：此文件等同于受信任电脑凭证，请仅传给自己的 iPhone 导入后删除原文件。")
        return dest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Export iPhone pairing file and DDI archive for A Console Mobile")
    parser.add_argument("--udid", help="Target iPhone UDID (defaults to first connected USB iPhone)")
    parser.add_argument("-o", "--output", type=Path, help="Output .mobiledevicepairing path")
    parser.add_argument("--export-ddi", action="store_true", help="Also package local iOS DDI Restore directory as ZIP")
    parser.add_argument("--ddi-only", action="store_true", help="Only package local iOS DDI Restore directory without USB iPhone")
    parser.add_argument("--ddi-dir", type=Path, help="Explicit path to iOS DDI Restore directory")
    parser.add_argument("--ddi-output", type=Path, default=Path("iOS-DDI-Restore.zip"), help="Output DDI ZIP path")
    args = parser.parse_args(argv)

    try:
        if not args.ddi_only:
            asyncio.run(export_pairing(args.udid, args.output))
        if args.export_ddi or args.ddi_only or args.ddi_dir is not None:
            restore_dir, _ = find_valid_ddi_restore_dir(args.ddi_dir)
            package_ddi_archive(restore_dir, args.ddi_output)
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
