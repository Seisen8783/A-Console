"""Mac-approved browser keys; no screen or command access before approval."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import threading
import time
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature


def unb64(value):
    if not isinstance(value, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,256}', value): raise ValueError('Invalid proof')
    return base64.urlsafe_b64decode(value + '=' * (-len(value) % 4))


def key_fingerprint(key):
    if not isinstance(key, dict) or key.get('kty') != 'EC' or key.get('crv') != 'P-256' or 'd' in key: raise ValueError('Invalid key')
    x, y = unb64(key.get('x')), unb64(key.get('y'))
    if len(x) != 32 or len(y) != 32: raise ValueError('Invalid key')
    ec.EllipticCurvePublicNumbers(int.from_bytes(x, 'big'), int.from_bytes(y, 'big'), ec.SECP256R1()).public_key()
    return hashlib.sha256(x + y).hexdigest()


def verify(key, text, signature):
    try:
        key_fingerprint(key)
        raw = unb64(signature)
        if len(raw) != 64: return False
        public = ec.EllipticCurvePublicNumbers(int.from_bytes(unb64(key['x']), 'big'), int.from_bytes(unb64(key['y']), 'big'), ec.SECP256R1()).public_key()
        public.verify(encode_dss_signature(int.from_bytes(raw[:32], 'big'), int.from_bytes(raw[32:], 'big')), text.encode(), ec.ECDSA(hashes.SHA256()))
        return True
    except Exception: return False


class BrowserPairing:
    def __init__(self, path, device, emit):
        self.path = Path(path) if path else None
        self.device = device
        self.emit = emit
        self.lock = threading.RLock()
        self.challenges, self.pending, self.sessions = {}, {}, {}
        self.trusted = {}
        self.attempts = []
        if self.path and self.path.exists():
            try:
                if self.path.stat().st_size > 1_048_576: raise ValueError()
                records = json.loads(self.path.read_text())
                if not isinstance(records, dict) or len(records) > 100: raise ValueError()
                for ident, r in records.items():
                    if key_fingerprint(r['key']) != r['fingerprint']: raise ValueError()
                    if isinstance(r['expires'], (int, float)) and r['expires'] > time.time(): self.trusted[ident] = r
            except Exception:
                self.trusted = {}  # Invalid storage never grants access.

    def scope(self, origin): return origin + '\n' + self.device

    def _prune(self):
        now = time.time()
        for table in [self.challenges, self.pending, self.sessions, self.trusted]:
            for ident in list(table):
                if table[ident]['expires'] <= now: del table[ident]

    def _save(self):
        if not self.path: raise ValueError('Remembering browsers is unavailable')
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        temporary = self.path.with_name(self.path.name + '.' + secrets.token_hex(8))
        try:
            with temporary.open('x', encoding='utf-8') as f:
                os.chmod(temporary, 0o600)
                json.dump(self.trusted, f)
            temporary.replace(self.path)
        finally:
            if temporary.exists(): temporary.unlink()

    def devices(self, origin):
        with self.lock:
            self._prune()
            return [{'id': i, 'name': r['name'], 'expires': r['expires'], 'fingerprint': r['fingerprint'][:12]}
                    for i, r in self.trusted.items() if r['scope'] == self.scope(origin)]

    def challenge(self, origin):
        with self.lock:
            self._prune()
            now = time.time()
            self.attempts = [t for t in self.attempts if t > now - 60]
            if len(self.attempts) >= 30 or len(self.challenges) >= 100: raise ValueError('Too many pairing attempts; wait a minute')
            self.attempts.append(now)
            ident, nonce = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
            self.challenges[ident] = {'nonce': nonce, 'scope': self.scope(origin), 'expires': now + 60}
            return {'id': ident, 'nonce': nonce, 'origin': origin}

    def _session(self, ident):
        if len(self.sessions) >= 256: del self.sessions[next(iter(self.sessions))]
        token = secrets.token_urlsafe(32)
        self.sessions[hashlib.sha256(token.encode()).hexdigest()] = {'trust': ident, 'expires': min(time.time() + 8 * 3600, self.trusted[ident]['expires'])}
        return token

    def request(self, origin, body):
        with self.lock:
            self._prune()
            challenge = self.challenges.pop(body.get('challengeId'), None)
            if not challenge or challenge['scope'] != self.scope(origin): raise ValueError('Pairing challenge expired')
            key = body.get('publicKey')
            fp = key_fingerprint(key)
            if not verify(key, 'aconsole.browser-pair.v1\n' + origin + '\n' + challenge['nonce'], body.get('signature')): raise ValueError('Invalid browser proof')
            ident = hashlib.sha256((self.scope(origin) + '\n' + fp).encode()).hexdigest()
            if ident in self.trusted: return {'state': 'approved'}, self._session(ident)
            for i, p in self.pending.items():
                if p['trust'] == ident: return {'state': 'pending', 'id': i, 'code': p['code']}, None
            if len(self.pending) >= 3 or len(self.trusted) >= 100: raise ValueError('Too many browsers; manage them on the Mac')
            name = body.get('name', '浏览器')
            if not isinstance(name, str) or not 1 <= len(name) <= 60 or any(ord(c) < 32 for c in name): raise ValueError('Invalid browser name')
            pending_id, code = secrets.token_urlsafe(32), f'{secrets.randbelow(1000000):06d}'
            self.pending[pending_id] = {'trust': ident, 'key': {k: key[k] for k in ['kty', 'crv', 'x', 'y']}, 'scope': self.scope(origin), 'fingerprint': fp,
                                        'name': name, 'expires': time.time() + 120, 'code': code, 'state': 'pending'}
            self.emit({'kind': 'pair-request', 'id': pending_id, 'name': name, 'code': code, 'expires': self.pending[pending_id]['expires']})
            return {'state': 'pending', 'id': pending_id, 'code': code}, None

    def decide(self, ident, approve):
        with self.lock:
            self._prune()
            p = self.pending.get(ident)
            if not p or p['state'] != 'pending': return
            p['state'] = 'denied'
            if approve:
                record = {k: p[k] for k in ['key', 'scope', 'fingerprint', 'name']}
                record['expires'] = time.time() + 30 * 86400
                self.trusted[p['trust']] = record
                try: self._save()
                except Exception:
                    self.trusted.pop(p['trust'], None)
                    return
                p['state'] = 'approved'

    def status(self, origin, body):
        with self.lock:
            self._prune()
            ident = body.get('id')
            p = self.pending.get(ident)
            if not p or p['scope'] != self.scope(origin) or not verify(p['key'], 'aconsole.browser-status.v1\n' + ident, body.get('signature')): raise ValueError('Pairing request expired')
            state = p['state']
            if state == 'approved' and p['trust'] not in self.trusted: return {'state': 'denied'}, None
            if state == 'approved':
                token = self._session(p['trust'])
                del self.pending[ident]
                return {'state': state}, token
            return {'state': state}, None

    def authorized(self, origin, token):
        with self.lock:
            self._prune()
            if not isinstance(token, str) or len(token) > 100: return False
            s = self.sessions.get(hashlib.sha256(token.encode()).hexdigest())
            record = self.trusted.get(s['trust']) if s else None
            return bool(record and record['scope'] == self.scope(origin))

    def revoke(self, origin, ident):
        with self.lock:
            record = self.trusted.get(ident)
            if record and record['scope'] == self.scope(origin):
                del self.trusted[ident]
                try: self._save()
                except Exception:
                    self.trusted[ident] = record
                    raise
