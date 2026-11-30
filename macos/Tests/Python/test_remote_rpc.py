import asyncio
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Sources/UnRealConsole/Resources'))
from remote_rpc import request, RemoteError

class RemoteRPCTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.directory = tempfile.TemporaryDirectory(dir='/tmp', prefix='ac-rpc-')
        self.socket = str(Path(self.directory.name) / 'c.sock')
        self.seen = []
        self.reply = b'{"kind":"text","text":"ok"}\n'
        self.delay = 0
        async def handle(reader, writer):
            try:
                self.seen.append(json.loads(await reader.readline()))
                await asyncio.sleep(self.delay)
                writer.write(self.reply)
                await writer.drain()
            finally:
                writer.close()
                await writer.wait_closed()
        self.server = await asyncio.start_unix_server(handle, path=self.socket)

    async def asyncTearDown(self):
        self.server.close()
        await self.server.wait_closed()
        self.directory.cleanup()

    async def testBoundRequest(self):
        await request(self.socket, 'test-device', 'press_button', button='home')
        self.assertEqual(self.seen[0]['expect_udid'], 'test-device')
        self.assertEqual(self.seen[0]['op'], 'press_button')
        self.assertTrue(self.seen[0]['cancel_on_close'])

    async def testRejectedActionIsNotRetriedOrLeaked(self):
        self.reply = b'{"kind":"error","message":"private screen text"}\n'
        with self.assertRaises(RemoteError) as error:
            await request(self.socket, 'device', 'tap', x=1, y=2)
        self.assertNotIn('private screen', str(error.exception))
        self.assertEqual(len(self.seen), 1)

    async def testMalformedResponse(self):
        self.reply = b'not json\n'
        with self.assertRaises(RemoteError):
            await request(self.socket, 'device', 'status')

    async def testTruncatedResponse(self):
        self.reply = b'{"kind":"text"}'
        with self.assertRaises(RemoteError):
            await request(self.socket, 'device', 'status')

    async def testUnknownOperationAndMissingDevice(self):
        with self.assertRaises(ValueError):
            await request(self.socket, 'device', 'shell')
        with self.assertRaises(ValueError):
            await request(self.socket, '', 'status')
        with self.assertRaises(ValueError):
            await request(self.socket, 'device', 'tap', expect_udid='other')
        self.assertEqual(self.seen, [])

    async def testTimeoutDoesNotReplayAction(self):
        # A service that accepts but never answers: caller must close instead of retrying.
        async def stall(reader, writer):
            try:
                self.seen.append(json.loads(await reader.readline()))
                await reader.read()
            finally:
                writer.close()
                await writer.wait_closed()
        self.server.close()
        await self.server.wait_closed()
        self.server = await asyncio.start_unix_server(stall, path=self.socket)
        with self.assertRaises(TimeoutError):
            await request(self.socket, 'device', 'tap', timeout=.05, x=1, y=2)
        self.assertEqual(len(self.seen), 1)
