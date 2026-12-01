"""Fail a public bundle build if it contains personal A Console runtime records."""
import argparse
import hashlib
from pathlib import Path

PRIVATE_DIRECTORIES = {"PrivateVault", "RemoteProfiles", "PrivateCloudflare", "RemoteRuntime", "LegacyBackups"}
PRIVATE_NAMES = {".dev.vars", ".env", "secrets.json", "wrangler.json", "wrangler.jsonc", "tunnel-token"}


def inspect(bundle, private_roots=(), forbidden_values=()):
    private_hashes = set()
    for root in private_roots:
        for path in root.rglob("*"):
            if path.is_file() and path.stat().st_size:
                private_hashes.add(hashlib.sha256(path.read_bytes()).digest())
    failures = []
    for path in bundle.rglob("*"):
        if not path.is_file():
            continue
        relative = path.relative_to(bundle)
        if (set(relative.parts) & PRIVATE_DIRECTORIES or path.name in PRIVATE_NAMES
                or path.suffix.lower() == ".acfriend"):
            failures.append((str(relative), "private configuration path"))
            continue
        content = path.read_bytes()
        if hashlib.sha256(content).digest() in private_hashes:
            failures.append((str(relative), "copy of a private record"))
        if any(value and value in content for value in forbidden_values):
            failures.append((str(relative), "private account value"))
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--private-root", type=Path, action="append", default=[])
    parser.add_argument("--forbidden-values", type=Path, help="Private file with one forbidden account value per line; values are never printed")
    args = parser.parse_args()
    if not args.bundle.is_dir():
        parser.error("bundle directory does not exist")
    values = args.forbidden_values.read_bytes().splitlines() if args.forbidden_values else []
    personal = Path.home() / "Library/Application Support/AConsole"
    default_roots = [personal / name for name in ("PrivateVault", "RemoteProfiles", "PrivateCloudflare")]
    failures = inspect(args.bundle, default_roots + args.private_root, values)
    for path, reason in failures:
        print(f"FAIL {path}: {reason}")
    if failures:
        raise SystemExit(1)
    print("Public bundle privacy check passed")


if __name__ == "__main__":
    main()
