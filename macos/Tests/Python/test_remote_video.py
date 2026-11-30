import http.client
import json
from pathlib import Path
import socket
import struct
import sys
import tempfile
import threading
import time
import types
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Sources/UnRealConsole/Resources'))
from remote_server import Gateway

class Host:
    closed = False
    def emit(self, event): pass
    def call(self, action): return {'ok':True,'state':{}}

class VideoTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='ac-v-');self.path=self.temp.name+'/s'
        self.listener=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM);self.listener.bind(self.path);self.listener.listen();self.listener.settimeout(.1)
        self.stop=threading.Event();self.closed=threading.Event();self.requests=[];self.oversized=False;self.failure=False
        self.producer=threading.Thread(target=self.produce,daemon=True);self.producer.start()
        page=Path(__file__).resolve().parents[2]/'Sources/UnRealConsole/Resources/RemoteWeb/index.html'
        self.host=Host();self.server=Gateway(types.SimpleNamespace(page=str(page),socket=self.path,udid='bound-phone'),self.host)
        self.thread=threading.Thread(target=self.server.serve_forever,daemon=True);self.thread.start()
    def tearDown(self):
        self.stop.set();self.host.closed=True;self.server.shutdown();self.server.server_close();self.listener.close();self.thread.join();self.producer.join(timeout=2);self.temp.cleanup()
    def produce(self):
        while not self.stop.is_set():
            try:conn,_=self.listener.accept()
            except socket.timeout:continue
            except OSError:return
            with conn:
                conn.settimeout(1)
                reader=conn.makefile('rb')
                try:
                    self.requests.append(json.loads(reader.readline()))
                    conn.sendall(json.dumps({'kind':'error' if self.failure else 'text','message':'private backend message'}).encode()+b'\n')
                    if self.failure:continue
                    config=json.dumps({'codec':'hvc1.1.6.L150.B0'}).encode()
                    conn.sendall(b'\0'+struct.pack('!I',len(config))+config)
                    if self.oversized:conn.sendall(b'\1'+struct.pack('!I',5*1024*1024));continue
                    while not self.stop.wait(.01):conn.sendall(b'\1\0\0\0\4fake')
                except (OSError,ValueError):pass
                finally:reader.close();self.closed.set()
    def open(self,path='/api/video',auth=True,extra=None,body=None):
        c=http.client.HTTPConnection('127.0.0.1',self.server.server_port,timeout=3)
        h={'Authorization':'Bearer '+self.server.token if auth else '', 'Origin':self.server.origin}
        if extra:h.update(extra)
        if body is not None:h['Content-Type']='application/json'
        c.request('POST' if body is not None else 'GET',path,body=json.dumps(body) if body is not None else None,headers=h)
        return c,c.getresponse()
    @staticmethod
    def packet(response):
        head=response.read(5)
        if len(head)!=5:return None
        return head[0],response.read(int.from_bytes(head[1:],'big'))
    def test_video_requires_auth_before_opening_phone(self):
        for extra in [{},{'Origin':'https://evil.invalid'},{'Host':'evil.invalid'}]:
            c,r=self.open(auth=False,extra=extra);self.assertIn(r.status,(401,403));r.read();c.close()
        self.assertFalse(self.requests)
    def test_stream_is_bound_and_ack_is_bounded(self):
        c,r=self.open();self.assertEqual(r.status,200)
        kind,raw=self.packet(r);self.assertEqual(kind,4);stream=json.loads(raw)['stream']
        self.assertEqual(self.packet(r)[0],0);self.assertEqual(self.packet(r),(1,b'fake'))
        self.assertEqual(self.requests[0]['expect_udid'],'bound-phone');self.assertTrue(self.requests[0]['cancel_on_close'])
        for count in [-1,True,10**20]:
            a,b=self.open('/api/video/ack',body={'stream':stream,'bytes':count});self.assertEqual(b.status,400);b.read();a.close()
        a,b=self.open('/api/video/ack',body={'stream':stream,'bytes':5+len(raw)});self.assertEqual(b.status,200);b.read();a.close()
        a,b=self.open();self.assertEqual(b.status,409);b.read();a.close()
        c.close();r.close();self.assertTrue(self.closed.wait(2))
    def test_revoke_terminates_existing_public_video(self):
        self.server.configure_remote({'origin':'https://mac.example.invalid','mode':'pairing','expires':time.time()+60})
        permitted=[True];self.server.pairing.authorized=lambda origin,cookie:permitted[0] and cookie=='test'
        c,r=self.open(extra={'Host':'mac.example.invalid','Origin':'https://mac.example.invalid','Cookie':'__Host-ac-session=test'})
        self.assertEqual(r.status,200);self.packet(r);self.packet(r)
        permitted[0]=False
        while self.packet(r) is not None:pass
        c.close();self.assertTrue(self.closed.wait(2))
    def test_oversized_frames_and_backend_failures_are_closed(self):
        self.oversized=True;c,r=self.open();self.assertEqual(r.status,200);self.packet(r);self.packet(r);self.assertIsNone(self.packet(r));c.close()
        self.oversized=False;self.failure=True;c,r=self.open();self.assertEqual(r.status,503);self.assertNotIn(b'private backend',r.read());c.close()

if __name__=='__main__':unittest.main()
