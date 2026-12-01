"""Exercise the HTTP gateway's parameter boundary and bound-device RPC delivery."""
import base64
import json
import unittest
from unittest.mock import patch
import test_remote_server

class RemoteControlsTests(test_remote_server.GatewayTests):
    def setUp(self):
        super().setUp()
        def call(action, payload=None):
            self.host.actions.append((action, payload))
            return {'ok': True, 'state': {}}
        self.host.call = call

    # The inherited tests use the original action recorder.
    def testDuplicateCommandExecutesOnlyOnce(self):
        body = self.command()
        self.assertEqual(self.fetch('/api/replay', body)[0], 200)
        self.assertEqual(self.fetch('/api/replay', body)[0], 200)
        self.assertEqual(self.host.actions, [('pause', None)])

    def send(self, **values):
        return self.fetch('/api/replay', dict(clientId='browser', requestId=str(len(self.host.actions)), **values))

    def testSeekPassesSecondsAndRejectsInvalidValues(self):
        self.assertEqual(self.send(action='seek', seconds=72.5)[0], 200)
        self.assertEqual(self.host.actions, [('seek', {'seconds': 72.5})])
        for value in [-1, True, '12', float('nan'), float('inf'), None]:
            self.assertEqual(self.send(action='seek', seconds=value)[0], 400)
        self.assertEqual(len(self.host.actions), 1)

    def testSettingsAreTypedAndAllowlisted(self):
        for key, value in [('pace','7:29'),('laps',3),('kilometers',1.5),('centerline',True),('east',-17.2),('lengthMode','kilometers'),('coordinateSystem','gcj02')]:
            self.assertEqual(self.send(action='setting', key=key, value=value)[0], 200)
            self.assertEqual(self.host.actions[-1], ('setting', {'key':key, 'value':value}))
        count = len(self.host.actions)
        for key, value in [('pace','3'),('pace','0:00'),('pace','3:99'),('laps',2.5),('laps',True),('kilometers',0),('kilometers',1001),('centerline','true'),('coordinateSystem','shell'),('east',float('nan')),('deviceID','other')]:
            self.assertEqual(self.send(action='setting', key=key, value=value)[0], 400)
        self.assertEqual(len(self.host.actions), count)

    def testImportAllowsOnlyBoundedTrackContents(self):
        data=base64.b64encode(b'<gpx/>').decode()
        self.assertEqual(self.send(action='import', name='../../route.gpx', data=data)[0], 200)
        self.assertEqual(self.host.actions[-1], ('import', {'name':'route.gpx','data':data}))
        for name, content in [('script.py',data),('route.gpx','!bad!'),('route.gpx','')]:
            self.assertEqual(self.send(action='import',name=name,data=content)[0], 400)

    def testSwipeAndLongPressReachOnlyBoundDevice(self):
        seen=[]
        async def fake(socket, udid, operation, **fields):
            seen.append((udid, operation, fields))
            return {'kind':'text','text':'ok'}
        with patch('remote_server.request', fake):
            for i, fields in enumerate([dict(action='swipe', **{'from':[300,400], 'to':[70,400]}), dict(action='longPress',point=[100,200])]):
                body=dict(clientId='browser', requestId=str(i), **fields)
                self.assertEqual(self.fetch('/api/phone',body)[0],200)
        self.assertEqual(seen, [('device','swipe',{'from':[300,400],'to':[70,400],'seconds':.35}),('device','long_press',{'x':100,'y':200,'seconds':.65})])

class HostPayloadTests(unittest.TestCase):
    def testLargePreviewReplyUnblocksHostRequest(self):
        import io
        import queue
        from remote_server import Host
        host = Host()
        result = queue.Queue(maxsize=1)
        host.pending['request'] = result
        response = dict(id='request', ok=True, state={'preview': [[117.123456, 37.123456, i, 0] for i in range(1200)]})
        encoded = json.dumps(response) + '\n'
        self.assertGreater(len(encoded), 16384)
        with patch('sys.stdin', io.StringIO(encoded)):
            host.receive()
        self.assertEqual(result.get_nowait(), response)
