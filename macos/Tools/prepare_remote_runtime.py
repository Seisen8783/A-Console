"""Stage a pinned, signature-verified macOS runtime. Never starts services."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

VERSION = '0.3.3'
PUBLISHER = 'Derrors/iphone-control'
KEY = bytes.fromhex('236a448214f88c1867e9f318e65d0a567fc0ed63ce771e586a0507abd0f8906f')
LIMIT = 128 * 1024 * 1024

def fetch(url, target, limit):
    subprocess.run(['/usr/bin/curl', '--fail', '--silent', '--show-error', '--location', '--proto', '=https',
                    '--proto-redir', '=https', '--connect-timeout', '15', '--max-time', '180',
                    '--retry', '3', '--retry-all-errors', '--retry-delay', '1', '--max-filesize', str(limit), '--output', str(target), url], check=True)
    if target.stat().st_size > limit: raise ValueError('Download exceeds limit')

def verify(manifest, signature, archive, target):
    Ed25519PublicKey.from_public_bytes(KEY).verify(signature, manifest)
    m = json.loads(manifest)
    name = f'iphone-control-v{VERSION}-{target}'
    if (m.get('schema') != 1 or m.get('publisher') != PUBLISHER or m.get('version') != VERSION
        or m.get('target') != target or m.get('asset') != name + '.tar.gz'
        or type(m.get('size')) is not int or not 0 < m['size'] <= LIMIT
        or len(archive) != m['size'] or hashlib.sha256(archive).hexdigest() != m.get('sha256')):
        raise ValueError('Release identity or digest mismatch')
    return name

def stage(destination, target):
    name = f'iphone-control-v{VERSION}-{target}'
    base = f'https://github.com/{PUBLISHER}/releases/download/v{VERSION}/{name}'
    with tempfile.TemporaryDirectory(prefix='ac-runtime-') as temp:
        root = Path(temp)
        for suffix, filename, limit in [('.manifest.json','manifest',16384),('.manifest.json.sig','sig',64),('.tar.gz','archive',LIMIT)]:
            fetch(base + suffix, root / filename, limit)
        manifest, signature, archive = [(root / p).read_bytes() for p in ('manifest','sig','archive')]
        verify(manifest, signature, archive, target)
        destination.mkdir(parents=True, exist_ok=True)
        total = 0
        extracted = set()
        with tarfile.open(fileobj=io.BytesIO(archive), mode='r:gz') as tar:
            for item in tar:
                if item.isdir() and item.name == name: continue
                p = Path(item.name)
                if (not item.isfile() or item.sparse is not None or str(p.parent) != name
                    or p.name in extracted or item.size < 0 or len(extracted) >= 64):
                    raise ValueError('Unsafe archive entry')
                total += item.size
                if total > 256 * 1024 * 1024: raise ValueError('Inflated release exceeds limit')
                extracted.add(p.name)
                if p.name == 'env.example': continue
                with tar.extractfile(item) as f:
                    data = f.read(item.size + 1)
                if len(data) != item.size: raise ValueError('Truncated entry')
                output = destination / p.name
                output.write_bytes(data)
                output.chmod(0o755 if p.name == 'iphone-control' else 0o644)
        if 'iphone-control' not in extracted or not any('LICENSE' in p.upper() for p in extracted):
            raise ValueError('Binary or third party license missing')
        (destination / 'release.manifest.json').write_bytes(manifest)
        (destination / 'release.manifest.sig').write_bytes(signature)
        found = subprocess.check_output([str(destination / 'iphone-control'), '--version'], timeout=15).decode().strip()
        if found != 'iphone-control ' + VERSION: raise ValueError('Runtime version mismatch')

def stage_cloudflared(destination, target):
    # The arm64 tgz currently differs from the publisher's checksum. Use its signed PKG instead.
    # pkgutil only expands the payload; it never executes the installer's postinstall script.
    arch = 'arm64' if target == 'macos-arm64' else 'amd64'
    hashes = {'arm64': '111085fc547a158401376582c342da9f1abd80e7e9eebe76770e1b9ed1f69a03',
              'amd64': 'ff0b005a556b5d3f8c247677bb5486bb5689888a2dd8da71815654462716df4a'}
    with tempfile.TemporaryDirectory(prefix='ac-tunnel-') as temp:
        package = Path(temp) / 'cloudflared.pkg'
        fetch(f'https://github.com/cloudflare/cloudflared/releases/download/2026.11.2/cloudflared-{arch}.pkg', package, LIMIT)
        if hashlib.sha256(package.read_bytes()).hexdigest() != hashes[arch]: raise ValueError('cloudflared package digest mismatch')
        signature = subprocess.check_output(['/usr/sbin/pkgutil', '--check-signature', str(package)], stderr=subprocess.STDOUT).decode()
        if 'Developer ID Installer: Cloudflare Inc. (68WVV388M8)' not in signature or 'trusted timestamp' not in signature:
            raise ValueError('cloudflared publisher signature mismatch')
        expanded = Path(temp) / 'expanded'
        subprocess.run(['/usr/sbin/pkgutil', '--expand-full', str(package), str(expanded)], check=True)
        payload = expanded / 'Payload/cloudflared'
        if not payload.is_file() or payload.is_symlink() or payload.stat().st_size > LIMIT: raise ValueError('Unexpected cloudflared payload')
        output = destination / 'cloudflared'; output.write_bytes(payload.read_bytes()); output.chmod(0o755)
        version = subprocess.check_output([str(output), '--version'], timeout=15).decode()
        if not version.startswith('cloudflared version 2026.11.2 '): raise ValueError('cloudflared version mismatch')
        fetch('https://raw.githubusercontent.com/cloudflare/cloudflared/2026.11.2/LICENSE', destination / 'cloudflared-LICENSE', 65536)

if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--destination', type=Path, required=True)
    p.add_argument('--target', choices=['macos-arm64','macos-x86_64'], required=True)
    a = p.parse_args()
    stage(a.destination, a.target)
    stage_cloudflared(a.destination, a.target)
