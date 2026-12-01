#!/usr/bin/env python3
"""Generate a SideStore / AltStore compatible source JSON (apps.json) for A Console Mobile."""

from __future__ import annotations

import argparse
from datetime import date
import hashlib
import json
from pathlib import Path
import sys


def sha256_digest(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open("rb") as fh:
        while chunk := fh.read(65536):
            hasher.update(chunk)
    return hasher.hexdigest()


def build_source_manifest(
    *,
    ipa_path: Path,
    version: str,
    download_url: str,
    release_date: str | None = None,
    version_notes: str = "支持 GPX / KML / KMZ 轨迹单机回放、AmneziaWG / LocalDevVPN 本机回环与 DDI 离线缓存挂载。",
) -> dict:
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA 文件不存在: {ipa_path}")
    if not download_url.startswith("https://"):
        raise ValueError("SideStore 下载地址必须为 https:// 链接。")

    size = ipa_path.stat().st_size
    if size <= 0:
        raise ValueError(f"IPA 文件为空: {ipa_path}")
    digest = sha256_digest(ipa_path)
    published_on = release_date or date.today().isoformat()

    return {
        "name": "A Console Mobile",
        "identifier": "com.unreal.console.source",
        "subtitle": "iOS 17.4+ 单机定位轨迹回放工具",
        "description": "无需日常连接电脑，在 iPhone 本机完成轨迹导入、配速回放、暂停跳转与恢复真实定位。",
        "apps": [
            {
                "name": "A Console",
                "bundleIdentifier": "com.unreal.console.mobile",
                "developerName": "UnReal",
                "subtitle": "iOS 17.4+ 单机轨迹回放控制台",
                "localizedDescription": (
                    "通过 lockdown 配对凭证与本机回环隧道（AmneziaWG / LocalDevVPN）在单台 iPhone 上"
                    "驱动 DVT LocationSimulation，支持后台保活回读校验与异常中断恢复。"
                ),
                "tintColor": "#0A84FF",
                "versions": [
                    {
                        "version": version,
                        "date": published_on,
                        "localizedDescription": version_notes,
                        "downloadURL": download_url,
                        "size": size,
                        "sha256": digest,
                        "minOSVersion": "17.4",
                    }
                ],
                "appPermissions": {
                    "entitlements": [],
                    "privacy": {
                        "NSLocationWhenInUseUsageDescription": "用于在后台保活定位回放并实时回读校验模拟坐标是否生效。",
                        "NSLocationAlwaysAndWhenInUseUsageDescription": "用于在切到其他应用时持续保持轨迹回放。",
                    },
                },
            }
        ],
        "news": [],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Generate SideStore apps.json for A Console Mobile")
    parser.add_argument("--ipa", type=Path, required=True, help="Path to built unsigned IPA")
    parser.add_argument("--version", required=True, help="Release version string (e.g. 0.1.0)")
    parser.add_argument("--download-url", required=True, help="HTTPS download URL for the IPA")
    parser.add_argument("--date", help="Release date YYYY-MM-DD (defaults to today)")
    parser.add_argument("--notes", default="支持 GPX / KML / KMZ 轨迹单机回放、AmneziaWG / LocalDevVPN 本机回环与 DDI 离线缓存挂载。")
    parser.add_argument("-o", "--output", type=Path, default=Path("dist/apps.json"), help="Output JSON path")
    args = parser.parse_args(argv)

    try:
        manifest = build_source_manifest(
            ipa_path=args.ipa,
            version=args.version,
            download_url=args.download_url,
            release_date=args.date,
            version_notes=args.notes,
        )
        out = args.output.expanduser().resolve()
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"Generated SideStore source manifest: {out}")
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
