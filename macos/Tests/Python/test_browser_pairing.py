import base64
import http.client
import json
from pathlib import Path
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest.mock import patch
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Sources/UnRealConsole/Resources'))
from remote_server import Gateway
from remote_pairing import BrowserPairing

def b64(raw): return base64.urlsafe_b64encode(raw).decode().rstrip('=')
def keys():
    private = ec.generate_private_key(ec.SECP256R1())
    n = private.public_key().public_numbers()
    return private, {'kty':'EC','crv':'P-256','x':b64(n.x.to_bytes(32,'big')),'y':b64(n.y.to_bytes(32,'big'))}
def sign(key, text):
    r,s=decode_dss_signature(key.sign(text.encode(),ec.ECDSA(hashes.SHA256())))
    return b64(r.to_bytes(32,'big')+s.to_bytes(32,'big'))
class Host:
    def __init__(self): self.events=[]; self.commands=[]
    def emit(self, event): self.events.append(event)
    def call(self, action): self.commands.append(action); return {'ok':True,'state':{'status':'ready'}}
class BrowserPairingTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.origin='https://mac-id.web.example.invalid'
        self.path=Path(self.temp.name)/'trusted.json';self.host=Host()
        page=Path(__file__).resolve().parents[2]/'Sources/UnRealConsole/Resources/RemoteWeb/index.html'
        self.server=Gateway(types.SimpleNamespace(page=str(page),socket='/none',udid='phone',trust_file=str(self.path)),self.host)
        self.server.configure_remote({'origin':self.origin,'mode':'pairing','expires':time.time()+300})
        self.thread=threading.Thread(target=self.server.serve_forever,daemon=True);self.thread.start()
    def tearDown(self):
        self.server.shutdown();self.server.server_close();self.thread.join();self.temp.cleanup()
    def fetch(self,path,body=None,cookie='',origin=None,headers=None):
        c=http.client.HTTPConnection('127.0.0.1',self.server.server_port,timeout=5)
        h={'Host':'mac-id.web.example.invalid','Origin':origin or self.origin,'Cookie':cookie}
        if headers:h.update(headers)
        if body is not None:h['Content-Type']='application/json'
        try:
            c.request('POST' if body is not None else 'GET',path,body=None if body is None else json.dumps(body),headers=h)
            r=c.getresponse();raw=r.read()
            return r.status, json.loads(raw) if r.getheader('Content-Type')=='application/json' else raw, dict(r.getheaders())
        finally:c.close()
    def ask(self,private,public):
        status,c,_=self.fetch('/api/pair/challenge');self.assertEqual(status,200)
        return self.fetch('/api/pair/request',{'challengeId':c['id'],'publicKey':public,'name':'Test browser','signature':sign(private,'aconsole.browser-pair.v1\n'+self.origin+'\n'+c['nonce'])})
    def poll(self,private,ident):return self.fetch('/api/pair/status',{'id':ident,'signature':sign(private,'aconsole.browser-status.v1\n'+ident)})
    def testAnonymousAndForgedHeadersNeverReachPhone(self):
        for path in ['/api/state','/api/screen']:
            self.assertEqual(self.fetch(path,headers={'Authorization':'Bearer '+self.server.token,'Cf-Access-Jwt-Assertion':'forged'})[0],401)
        self.assertEqual(self.fetch('/api/phone',{'action':'home','requestId':'a','clientId':'browser'})[0],401)
        self.assertEqual(self.host.commands,[])
        self.assertEqual(self.fetch('/')[0],200)
    def testPublicTopLevelNavigationFromAnotherSiteLoadsOnlyPairingPage(self):
        for site in ['same-site', 'cross-site']:
            headers = {'Sec-Fetch-Site': site, 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document'}
            self.assertEqual(self.fetch('/', headers=headers)[0], 200)
            for path in ['/api/state', '/api/pair/challenge', '/app.js']:
                self.assertEqual(self.fetch(path, headers=headers)[0], 403)
            self.assertEqual(self.fetch('/', headers={**headers, 'Sec-Fetch-Dest': 'iframe'})[0], 403)
            self.assertEqual(self.fetch('/', headers={**headers, 'Sec-Fetch-Mode': 'cors'})[0], 403)
            self.assertEqual(self.fetch('/', origin='https://attacker.invalid', headers=headers)[0], 403)
            self.assertEqual(self.fetch('/api/phone', {'action': 'home'}, headers=headers)[0], 403)
        self.assertEqual(self.host.commands, [])

    def testExplicitMacApprovalIssuesSecureCookieAndAllowsState(self):
        private,public=keys();status,asked,_=self.ask(private,public);self.assertEqual(status,200)
        self.assertEqual(self.poll(private,asked['id'])[1]['state'],'pending')
        stranger,_=keys();self.assertEqual(self.poll(stranger,asked['id'])[0],403)
        self.server.pair_message({'kind':'pair-decision','id':asked['id'],'approve':True})
        status,result,h=self.poll(private,asked['id']);self.assertEqual(result['state'],'approved')
        cookie=h['Set-Cookie'];self.assertIn('Secure; HttpOnly; SameSite=Strict',cookie)
        self.assertEqual(self.fetch('/api/state',cookie=cookie.split(';')[0])[0],200)
        self.assertEqual(self.fetch('/api/state',cookie=cookie.split(';')[0],origin='https://evil.invalid')[0],403)
        self.assertEqual(self.poll(private,asked['id'])[0],403,'approved request is consumed')
    def testDeniedRequestCannotGetCookie(self):
        private,public=keys();_,asked,_=self.ask(private,public)
        self.server.pair_message({'kind':'pair-decision','id':asked['id'],'approve':False})
        _,result,h=self.poll(private,asked['id']);self.assertEqual(result['state'],'denied');self.assertNotIn('Set-Cookie',h)
    def testRememberedBrowserSurvivesRestartAndRevocation(self):
        private,public=keys();_,asked,_=self.ask(private,public)
        self.server.pair_message({'kind':'pair-decision','id':asked['id'],'approve':True})
        self.poll(private,asked['id'])
        self.server.pairing=BrowserPairing(str(self.path),'phone',self.host.emit)
        _,result,h=self.ask(private,public);self.assertEqual(result['state'],'approved')
        cookie=h['Set-Cookie'].split(';')[0];device=self.server.pairing.devices(self.origin)[0]
        self.server.pair_message({'kind':'pair-revoke','id':device['id']})
        self.assertEqual(self.fetch('/api/state',cookie=cookie)[0],401)
        self.server.pairing=BrowserPairing(str(self.path),'phone',self.host.emit)
        self.assertEqual(self.ask(private,public)[1]['state'],'pending')
    def testDifferentPhoneAndOriginRequireNewApproval(self):
        private,public=keys();_,asked,_=self.ask(private,public)
        self.server.pair_message({'kind':'pair-decision','id':asked['id'],'approve':True});self.poll(private,asked['id'])
        self.server.pairing=BrowserPairing(str(self.path),'another-phone',self.host.emit)
        self.assertEqual(self.ask(private,public)[1]['state'],'pending')
        manager=BrowserPairing(str(self.path),'phone',self.host.emit)
        self.assertEqual(manager.devices('https://other.invalid'),[])
    def testCookieExpiryAndCloudLeaseFailClosed(self):
        private,public=keys();_,asked,_=self.ask(private,public)
        self.server.pair_message({'kind':'pair-decision','id':asked['id'],'approve':True})
        _,_,h=self.poll(private,asked['id']);cookie=h['Set-Cookie'].split(';')[0]
        with patch('remote_pairing.time.time',return_value=time.time()+8*3600+1):
            self.assertFalse(self.server.pairing.authorized(self.origin,cookie.split('=',1)[1]))
        self.server.remote['expires']=time.time()-1
        self.assertEqual(self.fetch('/api/state',cookie=cookie)[0],403)
    def testChallengeReplayAndPrivateKeyFieldsRejected(self):
        private,public=keys();_,c,_=self.fetch('/api/pair/challenge')
        body={'challengeId':c['id'],'publicKey':public,'name':'Browser','signature':sign(private,'aconsole.browser-pair.v1\n'+self.origin+'\n'+c['nonce'])}
        self.assertEqual(self.fetch('/api/pair/request',body)[0],200)
        self.assertEqual(self.fetch('/api/pair/request',body)[0],403)
        public['d']='private-not-accepted'
        self.assertEqual(self.ask(private,public)[0],403)
    def testRateLimitAndCorruptRememberedStorageFailClosed(self):
        for _ in range(30):self.fetch('/api/pair/challenge')
        self.assertEqual(self.fetch('/api/pair/challenge')[0],429)
        self.path.write_text('{bad')
        manager=BrowserPairing(str(self.path),'phone',self.host.emit)
        self.assertEqual(manager.devices(self.origin),[])
        self.assertFalse(manager.authorized(self.origin,'forged'))
    def testCannotApproveWithoutSavingTrust(self):
        private,public=keys();_,asked,_=self.ask(private,public)
        with patch.object(self.server.pairing,'_save',side_effect=OSError()):
            self.server.pair_message({'kind':'pair-decision','id':asked['id'],'approve':True})
        self.assertEqual(self.poll(private,asked['id'])[1]['state'],'denied')
