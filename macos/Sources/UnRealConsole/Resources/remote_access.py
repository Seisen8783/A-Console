"""Validate Cloudflare Access at the origin; trust neither email headers nor forwarding headers."""
import base64
import json
import math
import re
import threading
import time
import urllib.request
import ssl
import certifi
from cryptography.hazmat.primitives.asymmetric import rsa, padding
from cryptography.hazmat.primitives import hashes

def decode(value):
    if not isinstance(value, str) or len(value) > 16384 or not re.fullmatch(r'[A-Za-z0-9_-]*', value): raise ValueError('Invalid token')
    return base64.urlsafe_b64decode(value + '=' * (-len(value) % 4))

class AccessVerifier:
    def __init__(self):
        self.keys = {}
        self.lock = threading.Lock()
    def verify(self, token, config):
        now = time.time()
        if now >= config['expires'] or not isinstance(token, str) or len(token) > 16384: return False
        try:
            h,p,s = token.split('.')
            header,claims = json.loads(decode(h)),json.loads(decode(p))
            audience = claims.get('aud', [])
            if isinstance(audience, str): audience = [audience]
            exp = claims.get('exp')
            if (header.get('alg') != 'RS256' or not isinstance(exp, (int,float)) or not math.isfinite(exp)
                or exp <= now or claims.get('nbf',0) > now+30 or claims.get('iat',0) > now+30
                or claims.get('iss') != 'https://' + config['team'] or config['aud'] not in audience
                or claims.get('email','').lower() != config['email'].lower()): return False
            team = config['team']
            if not re.fullmatch(r'[a-z0-9-]+\.cloudflareaccess\.com', team): return False
            with self.lock:
                cached = self.keys.get(team)
                if not cached or cached[0] < now:
                    # Destination is strictly constructed from the configured Cloudflare team, never a JWT URL.
                    url = 'https://' + team + '/cdn-cgi/access/certs'
                    opener = urllib.request.build_opener(NoRedirect(), urllib.request.HTTPSHandler(context=ssl.create_default_context(cafile=certifi.where())))
                    with opener.open(url, timeout=8) as r:
                        data = r.read(262145)
                    if len(data) > 262144: return False
                    entries = json.loads(data)['keys']
                    cached = (now+60, entries)
                    self.keys = {team: cached}
                key = next(k for k in cached[1] if k.get('kid') == header.get('kid') and k.get('kty') == 'RSA')
            n,e = int.from_bytes(decode(key['n']), 'big'),int.from_bytes(decode(key['e']), 'big')
            if n.bit_length() < 2048: return False
            rsa.RSAPublicNumbers(e,n).public_key().verify(decode(s), (h+'.'+p).encode(), padding.PKCS1v15(), hashes.SHA256())
            return True
        except Exception: return False

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs): return None
