import http.client
import json
from pathlib import Path
import sys
import threading
import types
import unittest
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Sources/UnRealConsole/Resources'))
from remote_server import Gateway

class StubHost:
    def __init__(self): self.actions = []
    def call(self, action):
        self.actions.append(action)
        return {'ok': True, 'state': {'status': 'ready'}}

class GatewayTests(unittest.TestCase):
    def setUp(self):
        self.host = StubHost()
        page = Path(__file__).resolve().parents[2] / 'Sources/UnRealConsole/Resources/RemoteWeb/index.html'
        self.server = Gateway(types.SimpleNamespace(page=str(page), socket='/nonexistent', udid='device'), self.host)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
    def tearDown(self):
        self.server.shutdown(); self.server.server_close(); self.thread.join()
    def fetch(self, path, body=None, headers=None):
        c = http.client.HTTPConnection('127.0.0.1', self.server.server_port, timeout=5)
        defaults = {'Authorization': 'Bearer ' + self.server.token, 'Origin': self.server.origin}
        if headers: defaults.update(headers)
        payload = None if body is None else json.dumps(body)
        if payload is not None: defaults['Content-Type'] = 'application/json'
        try:
            c.request('POST' if body is not None else 'GET', path, body=payload, headers=defaults)
            r = c.getresponse(); return r.status, r.read()
        finally: c.close()
    def command(self, **changes):
        return dict(action='pause', requestId='one', clientId='browser', **changes)
    def testUntrustedOriginsAndMissingCredentialsCannotRead(self):
        self.assertEqual(self.fetch('/api/state', headers={'Authorization': ''})[0], 401)
        self.assertEqual(self.fetch('/api/state', headers={'Origin': 'https://evil.invalid'})[0], 403)
        self.assertEqual(self.fetch('/api/state', headers={'Host': 'evil.invalid'})[0], 403)
        self.assertEqual(self.host.actions, [])
    def testDuplicateCommandExecutesOnlyOnce(self):
        b = self.command()
        self.assertEqual(self.fetch('/api/replay', b)[0], 200)
        self.assertEqual(self.fetch('/api/replay', b)[0], 200)
        self.assertEqual(self.host.actions, ['pause'])
    def testSecondControllerAndShellAreRejected(self):
        self.fetch('/api/replay', self.command())
        self.assertEqual(self.fetch('/api/replay', dict(action='start', requestId='two', clientId='other'))[0], 409)
        self.assertEqual(self.fetch('/api/replay', dict(action='shell', requestId='three', clientId='browser'))[0], 400)
    def testInvalidCoordinatesAreNotDelivered(self):
        for point in [[float('nan'), 0], [-1, 0], [True, 0], [5000, 0], [1]]:
            b = dict(action='tap', point=point, requestId='tap', clientId='browser')
            self.assertEqual(self.fetch('/api/phone', b)[0], 400)
    def testNoConfigurationOrArbitraryFilesAreServed(self):
        self.assertEqual(self.fetch('/../remote_server.py')[0], 404)
        self.assertEqual(self.fetch('/api/profile')[0], 404)
        status, body = self.fetch('/')
        self.assertEqual(status, 200)
        self.assertNotIn(self.server.token.encode(), body)
    def testScreenshotUsesBoundDeviceWithoutExposingCaption(self):
        async def fake(socket, udid, op, **kw):
            self.assertEqual(udid, 'device')
            return {'jpeg_base64': 'jpeg', 'geometry': {}, 'caption': 'private-caption'}
        with patch('remote_server.request', fake):
            status, body = self.fetch('/api/screen')
        self.assertEqual(status, 200)
        self.assertNotIn(b'private-caption', body)
