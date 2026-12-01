"""Loopback-only A Console control gateway. Credentials and frames are never logged."""
import argparse
import asyncio
import hmac
import http.server
import json
import math
import queue
import secrets
import socket
import struct
import sys
import threading
import time
import uuid
from urllib.parse import urlsplit
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from remote_rpc import request
from remote_access import AccessVerifier
from remote_pairing import BrowserPairing
from http.cookies import SimpleCookie

MAX_BODY = 16_384
ACTIONS = {'anchor', 'start', 'pause', 'resume', 'restart', 'restore', 'seek', 'setting', 'bundled', 'campus', 'refresh', 'dismissPending', 'import'}

def replay_payload(b):
    """Validate arguments before acquiring the controller lease or forwarding to Swift."""
    action = b['action']
    def number(value, low, high):
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or not low <= value <= high:
            raise ValueError()
        return value
    if action == 'seek': return {'seconds': number(b.get('seconds'), 0, 1e9)}
    if action == 'import':
        import base64
        name, data = b.get('name'), b.get('data')
        if not isinstance(name, str) or not 0 < len(name) <= 200 or Path(name).suffix.lower() not in {'.gpx', '.xml', '.kml', '.kmz'}: raise ValueError()
        if not isinstance(data, str) or len(data) > 5_592_408: raise ValueError()
        decoded = base64.b64decode(data, validate=True)
        if not 0 < len(decoded) <= 4 * 1024 * 1024: raise ValueError()
        return {'name': Path(name).name, 'data': data}
    if action != 'setting': return {}
    key, value = b.get('key'), b.get('value')
    choices = {'coordinateSystem': {'wgs84', 'gcj02', 'bd09'}, 'reportAlignment': {'asIs', 'pullBackOneDatum'}, 'lengthMode': {'laps', 'kilometers'}}
    if key in choices:
        if not isinstance(value, str) or value not in choices[key]: raise ValueError()
    elif key == 'centerline':
        if not isinstance(value, bool): raise ValueError()
    elif key == 'pace':
        import re
        if not isinstance(value, str) or not re.fullmatch(r'[0-9]{1,2}:[0-5][0-9]', value) or int(value.replace(':', '')) == 0: raise ValueError()
    elif key == 'laps':
        number(value, 1, 99)
        if int(value) != value: raise ValueError()
    elif key == 'kilometers': number(value, .001, 1000)
    elif key in {'east', 'north'}: number(value, -100000, 100000)
    else: raise ValueError()
    return {'key': key, 'value': value}

class Host:
    def __init__(self):
        self.pending = {}
        self.lock = threading.Lock()
        self.output = threading.Lock()
        self.closed = False
        self.on_config = lambda _: None
        self.on_pair = lambda _: None
    def emit(self, event):
        with self.output: print(json.dumps(event), flush=True)
    def call(self, action, payload=None):
        key = uuid.uuid4().hex
        result = queue.Queue(maxsize=1)
        with self.lock:
            if self.closed: raise RuntimeError('Mac connection closed')
            self.pending[key] = result
        try:
            with self.output:
                print(json.dumps({'kind': 'host-request', 'id': key, 'action': action, 'payload': payload or {}, 'expiresAt': time.time() + 7.5}), flush=True)
            answer = result.get(timeout=8)
            if answer is None: raise RuntimeError('Mac connection closed')
            return answer
        finally:
            with self.lock: self.pending.pop(key, None)
    def receive(self):
        try:
            for line in sys.stdin:
                if len(line) > 1024 * 1024: continue
                try: message = json.loads(line)
                except ValueError: continue
                if not isinstance(message, dict): continue
                if message.get('kind') in ('pair-decision', 'pair-revoke'):
                    try: self.on_pair(message)
                    except Exception: self.emit({'kind': 'pair-error', 'message': '浏览器授权操作未完成，请检查本机文件权限后重试'})
                    continue
                if message.get('kind') == 'remote-config':
                    self.on_config(message)
                    continue
                with self.lock:
                    target = self.pending.get(message.get('id'))
                    if target and target.empty(): target.put_nowait(message)
        finally:
            with self.lock:
                self.closed = True
                for q in self.pending.values():
                    if q.empty(): q.put_nowait(None)

class Gateway(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False
    def __init__(self, args, host):
        self.args, self.host = args, host
        self.remote = None
        self.access = AccessVerifier()
        self.pairing = BrowserPairing(getattr(args, 'trust_file', None), args.udid, self.emit)
        host.on_pair = self.pair_message
        host.on_config = self.configure_remote
        self.token = secrets.token_urlsafe(32)
        self.controller = None
        self.controller_seen = 0
        self.action_lock = threading.Lock()
        self.screen_lock = threading.Lock()
        self.video_lock = threading.Lock()
        self.video_sessions = {}
        self.video_guard = threading.Lock()
        self.actions = {}  # idempotency outcomes, bounded to 128
        self.page = Path(args.page).read_bytes()
        super().__init__(('127.0.0.1', 0), Handler)
        self.origin = f'http://127.0.0.1:{self.server_port}'
    def emit(self, event):
        if hasattr(self.host, 'emit'): self.host.emit(event)
    def pair_message(self, message):
        if not self.remote or self.remote.get('mode') != 'pairing': return
        if message.get('kind') == 'pair-decision': self.pairing.decide(message.get('id'), message.get('approve') is True)
        elif message.get('kind') == 'pair-revoke': self.pairing.revoke(self.remote['origin'], message.get('id'))
        self.emit({'kind': 'pair-devices', 'devices': self.pairing.devices(self.remote['origin'])})
    def configure_remote(self, message):
        self.remote = None
        try:
            u = urlsplit(message['origin'])
            if (u.scheme != 'https' or not u.hostname or u.port or u.username or u.password
                or u.path not in ('', '/') or u.query or u.fragment
                or not isinstance(message['expires'], (int,float)) or not time.time() < message['expires'] <= time.time()+330
                or message.get('mode', 'access') not in ('access', 'pairing')):
                return
            if message.get('mode', 'access') == 'access' and (not isinstance(message.get('aud'), str) or not 0 < len(message['aud']) <= 256 or not isinstance(message.get('email'), str) or '@' not in message['email'] or not isinstance(message.get('team'), str)): return
            self.remote = dict(message, origin='https://' + u.hostname, host=u.hostname)
            self.emit({'kind': 'pair-devices', 'devices': self.pairing.devices(self.remote['origin'])})
        except (KeyError, ValueError, TypeError): pass

    def control(self, client, rid, operation):
        if not client or len(client) > 80 or not rid or len(rid) > 80: return 400, {'error': 'Invalid request identity'}
        if not self.action_lock.acquire(blocking=False): return 409, {'error': 'Another operation is running'}
        try:
            now = time.monotonic()
            if self.controller != client and now - self.controller_seen < 30: return 409, {'error': 'Another browser controls this session'}
            self.controller, self.controller_seen = client, now
            key = (client, rid)
            if key in self.actions: return self.actions[key]
            try: answer = operation()
            except Exception: answer = (502, {'error': 'Operation outcome unknown; refresh before trying again'})
            self.actions[key] = answer
            if len(self.actions) > 128: del self.actions[next(iter(self.actions))]
            return answer
        finally: self.action_lock.release()

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.0'
    def log_message(self, *args): pass
    def setup(self):
        super().setup()
        self.connection.settimeout(10)
    def reply(self, status, value, content='application/json', session=None):
        body = value if isinstance(value, bytes) else json.dumps(value, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header('Content-Type', content)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        if session: self.send_header('Set-Cookie', '__Host-ac-session=' + session + '; Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=28800')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('Content-Security-Policy', "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        self.end_headers()
        try: self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError): pass
    def checked(self):
        expected = f'127.0.0.1:{self.server.server_port}'
        remote = self.server.remote
        public = remote and self.headers.get_all('Host') == [remote['host']]
        if public:
            assertions = self.headers.get_all('Cf-Access-Jwt-Assertion') or []
            if time.time() >= remote['expires'] or (remote.get('mode') != 'pairing' and (len(assertions) != 1 or not self.server.access.verify(assertions[0], remote))):
                self.reply(403, {'error': 'Cloud authorization expired or rejected'}); return False
            expected = remote['host']
        self.is_public = bool(public)
        self.expected_origin = remote['origin'] if public else self.server.origin
        if self.headers.get_all('Host') != [expected]:
            self.reply(403, {'error': 'Host rejected'}); return False
        if self.headers.get('Origin') not in (None, self.expected_origin):
            self.reply(403, {'error': 'Origin rejected'}); return False
        # A top-level visit to the public pairing page is safe even when opened from another site.
        # Keep strict fetch metadata checks for APIs, subresources and embedded documents.
        public_navigation = (public and self.command == 'GET' and self.path == '/'
                             and self.headers.get('Sec-Fetch-Mode') == 'navigate'
                             and self.headers.get('Sec-Fetch-Dest') == 'document'
                             and self.headers.get('Sec-Fetch-Site') in ('same-site', 'cross-site'))
        if self.headers.get('Sec-Fetch-Site') not in (None, 'same-origin', 'none') and not public_navigation:
            self.reply(403, {'error': 'Cross-site request rejected'}); return False
        return True
    def authorized(self):
        if not self.checked(): return False
        if self.is_public:
            if self.server.remote.get('mode') != 'pairing': return True
            if self.server.pairing.authorized(self.expected_origin, self.session_cookie()): return True
            self.reply(401, {'error': '请先请求配对，并在 Mac 上确认'})
            return False
        provided = self.headers.get('Authorization', '')
        if not hmac.compare_digest(provided, 'Bearer ' + self.server.token):
            self.reply(401, {'error': 'Session expired; reopen from Mac'}); return False
        return True
    def session_cookie(self):
        try:
            raw = self.headers.get('Cookie', '')
            if sum(p.strip().startswith('__Host-ac-session=') for p in raw.split(';')) != 1: return ''
            return SimpleCookie(raw)['__Host-ac-session'].value
        except Exception: return ''
    def do_GET(self):
        if not self.checked(): return
        if self.is_public and self.server.remote.get('mode') == 'pairing':
            if self.path == '/api/pair/session':
                self.reply(200, {'paired': self.server.pairing.authorized(self.expected_origin, self.session_cookie())}); return
            if self.path == '/api/pair/challenge':
                try: self.reply(200, self.server.pairing.challenge(self.expected_origin))
                except ValueError: self.reply(429, {'error': '配对请求过多，请稍后重试'})
                return
        if self.path in ('/', '/app.js', '/display.js', '/app.css', '/AlibabaPuHuiTi3.woff2'):
            if self.path == '/': self.reply(200, self.server.page, 'text/html; charset=utf-8')
            else:
                p = Path(self.server.args.page).with_name(self.path[1:])
                self.reply(200, p.read_bytes(), 'font/woff2' if self.path.endswith('.woff2') else 'text/javascript' if self.path.endswith('.js') else 'text/css')
            return
        if not self.authorized(): return
        try:
            if self.path == '/api/state':
                answer = self.server.host.call('snapshot')
                self.reply(200, answer.get('state', {}))
            elif self.path == '/api/video':
                self.video(); return
            elif self.path == '/api/screen':
                if not self.server.screen_lock.acquire(blocking=False):
                    self.reply(429, {'error': 'Frame pending'}); return
                try:
                    answer = asyncio.run(request(self.server.args.socket, self.server.args.udid, 'screenshot', region=None))
                    self.reply(200, {'jpeg': answer.get('jpeg_base64'), 'geometry': answer.get('geometry')})
                finally: self.server.screen_lock.release()
            else: self.reply(404, {'error': 'Not found'})
        except Exception: self.reply(503, {'error': 'Device or Mac is not ready'})
    def do_POST(self):
        if not self.checked(): return
        if self.headers.get('Origin') != self.expected_origin:
            self.reply(403, {'error': 'Origin required'}); return
        if self.headers.get('Content-Type') != 'application/json' or self.headers.get('Transfer-Encoding'):
            self.reply(400, {'error': 'JSON required'}); return
        try:
            n = int(self.headers.get('Content-Length', '0'))
            if not 0 < n <= (6 * 1024 * 1024 if self.path == '/api/replay' else MAX_BODY): raise ValueError()
            b = json.loads(self.rfile.read(n))
            if not isinstance(b, dict): raise ValueError()
            if self.path in ('/api/pair/request', '/api/pair/status'):
                if not self.is_public or self.server.remote.get('mode') != 'pairing':
                    self.reply(403, {'error': 'Pairing unavailable'}); return
                try:
                    result, token = (self.server.pairing.request if self.path.endswith('/request') else self.server.pairing.status)(self.expected_origin, b)
                    self.reply(200, result, session=token)
                except (ValueError, TypeError, KeyError): self.reply(403, {'error': '配对未完成或已过期，请重试'})
                return
            if not self.authorized(): return
            if self.path == '/api/video/ack':
                with self.server.video_guard:
                    video = self.server.video_sessions.get(b.get('stream'))
                    if video is None or video['owner'] != self.video_owner(): raise ValueError()
                    count = b.get('bytes')
                    if isinstance(count, bool) or not isinstance(count, int) or not video['acked'] <= count <= video['sent']: raise ValueError()
                    video['acked'] = count; video['seen'] = time.monotonic()
                    if b.get('keyframe') is True: video['key'] = True
                self.reply(200, {'ok': True}); return
            action, rid, client = b.get('action'), b.get('requestId'), b.get('clientId')
            if not isinstance(rid, str) or not isinstance(client, str): raise ValueError()
            if self.path == '/api/replay' and action in ACTIONS:
                payload = replay_payload(b)
                def operation():
                    answer = self.server.host.call(action, payload) if payload else self.server.host.call(action)
                    return (200 if answer.get('ok') else 409), answer
            elif self.path == '/api/phone':
                op, fields = self.phone(b)
                def operation():
                    asyncio.run(request(self.server.args.socket, self.server.args.udid, op, **fields))
                    return 200, {'ok': True}
            else: raise ValueError()
        except (ValueError, TypeError, KeyError):
            self.reply(400, {'error': 'Invalid command'}); return
        status, answer = self.server.control(client, rid, operation)
        self.reply(status, answer)
    def video_owner(self):
        return self.session_cookie() if self.is_public else self.headers.get('Authorization', '')
    def video_alive(self):
        if getattr(self.server.host, 'closed', False): return False
        if not self.is_public: return True
        remote = self.server.remote
        return bool(remote and remote['origin'] == self.expected_origin and time.time() < remote['expires']
                    and remote.get('mode') == 'pairing'
                    and self.server.pairing.authorized(self.expected_origin, self.session_cookie()))
    def video(self):
        # A bounded, read-only Annex-B stream. Never connect to an arbitrary backend or another UDID.
        if self.is_public and self.server.remote.get('mode') != 'pairing':
            self.reply(409, {'error': 'Upgrade pairing mode before streaming'}); return
        if not self.server.video_lock.acquire(blocking=False):
            self.reply(409, {'error': 'Another browser is viewing video'}); return
        upstream = None; source = None; started = False
        stream = secrets.token_urlsafe(24)
        state = {'owner': self.video_owner(), 'sent': 0, 'acked': 0, 'seen': time.monotonic(), 'key': False}
        def read_exact(count):
            out = bytearray()
            while len(out) < count:
                part = source.read(count - len(out))
                if not part: raise EOFError()
                out.extend(part)
            return bytes(out)
        def send(kind, body):
            packet = bytes([kind]) + struct.pack('!I', len(body)) + body
            with self.server.video_guard: state['sent'] += len(packet)
            self.wfile.write(packet); self.wfile.flush()
        try:
            upstream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); upstream.settimeout(12)
            upstream.connect(self.server.args.socket)
            upstream.sendall(json.dumps({'op': 'screen_stream', 'expect_udid': self.server.args.udid,
                                         'cancel_on_close': True, 'lang': 'en'}).encode() + b'\n')
            source = upstream.makefile('rb')
            answer = json.loads(source.readline(65536))
            if answer.get('kind') != 'text': raise ValueError('Unavailable')
            # Revocation may have happened while the phone was opening its stream.
            if not self.video_alive(): return
            with self.server.video_guard: self.server.video_sessions[stream] = state
            self.send_response(200)
            self.send_header('Content-Type', 'application/octet-stream')
            self.send_header('Cache-Control', 'no-store, no-transform')
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Connection', 'close')
            self.end_headers(); started = True; self.close_connection = True
            send(4, json.dumps({'stream': stream, 'targetFPS': 60}).encode())
            need_key = False; asked = 0.0
            while self.video_alive():
                head = read_exact(5); kind, length = head[0], int.from_bytes(head[1:], 'big')
                if kind not in (0, 1, 2, 3) or not 0 < length <= 4 * 1024 * 1024: break
                body = read_exact(length)
                if not self.video_alive(): break
                now = time.monotonic()
                with self.server.video_guard:
                    behind = state['sent'] - state['acked'] > 512 * 1024 or now - state['seen'] > 1.5
                    request_key = state['key']; state['key'] = False
                if now - state['seen'] > 6: break
                if request_key or (behind and kind in (1, 2)): need_key = True
                if need_key and now - asked >= .5:
                    upstream.sendall(b'K'); asked = now
                if kind in (1, 2) and need_key:
                    if kind != 1 or behind: continue
                    need_key = False
                send(kind, body)
        except Exception:
            if not started: self.reply(503, {'error': 'Native video unavailable; use screenshot preview'})
        finally:
            with self.server.video_guard: self.server.video_sessions.pop(stream, None)
            if source: source.close()
            if upstream: upstream.close()
            self.server.video_lock.release()

    @staticmethod
    def phone(b):
        def point(value):
            if not isinstance(value, list) or len(value) != 2: raise ValueError()
            if any(isinstance(x, bool) or not isinstance(x, (int, float)) or not math.isfinite(x) or not 0 <= x <= 4096 for x in value): raise ValueError()
            return value
        if b['action'] == 'home': return 'press_button', {'button': 'home'}
        if b['action'] == 'tap':
            x,y = point(b['point']); return 'tap', {'x': x, 'y': y}
        if b['action'] == 'longPress':
            x,y = point(b['point']); return 'long_press', {'x': x, 'y': y, 'seconds': .65}
        if b['action'] == 'swipe': return 'swipe', {'from': point(b['from']), 'to': point(b['to']), 'seconds': .35}
        if b['action'] == 'type' and isinstance(b.get('text'), str) and 0 < len(b['text']) <= 2000:
            return 'type_text', {'text': b['text'], 'submit': False}
        raise ValueError()

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--socket', required=True)
    parser.add_argument('--udid', required=True)
    parser.add_argument('--page', required=True)
    parser.add_argument('--trust-file')
    args = parser.parse_args()
    host = Host()
    server = Gateway(args, host)
    def read():
        host.receive()
        server.shutdown()  # Closing the webpage does not close stdin; only the Mac owns this lifecycle.
    threading.Thread(target=read, daemon=True).start()
    print(json.dumps({'kind': 'ready', 'url': server.origin + '/#' + server.token}), flush=True)
    try: server.serve_forever(poll_interval=.2)
    finally: server.server_close()
