#!/usr/bin/env python3
"""Check a public package against private pairing references without printing secrets."""
import argparse
import base64
import json
from pathlib import Path
import plistlib


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("--private-reference", action="append", default=[], type=Path)
    args = parser.parse_args()
    if not args.directory.is_dir():
        parser.error("directory must exist")
    needles = set()
    for reference in args.private_reference:
        record = plistlib.loads(reference.read_bytes())
        for key in ("private_key", "HostPrivateKey", "RootPrivateKey"):
            value = record.get(key)
            if isinstance(value, str):
                value = value.encode()
            if isinstance(value, bytes) and len(value) >= 16:
                needles.update([value, base64.b64encode(value), value.hex().encode()])
    failures = []
    count = 0
    for path in args.directory.rglob("*"):
        if not path.is_file() or path.is_symlink():
            continue
        count += 1
        if path.suffix.lower() in (".mobiledevicepairing", ".mobileprovision", ".p12", ".pfx"):
            failures.append(str(path.relative_to(args.directory)) + ": private file type")
        content = path.read_bytes()
        if any(value in content for value in needles):
            failures.append(str(path.relative_to(args.directory)) + ": private reference matched")
    print(json.dumps({"passed": not failures, "filesChecked": count,
                      "privateReferencesChecked": len(args.private_reference),
                      "failures": failures}, ensure_ascii=False))
    raise SystemExit(bool(failures))


if __name__ == "__main__":
    main()
