import base64
import json
from pathlib import Path
import sys
import time
import unittest
from cryptography.hazmat.primitives.asymmetric import rsa,padding
from cryptography.hazmat.primitives import hashes
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Sources/UnRealConsole/Resources'))
from remote_access import AccessVerifier

def b64(data): return base64.urlsafe_b64encode(data).decode().rstrip('=')
def field(n): return b64(n.to_bytes((n.bit_length()+7)//8,'big'))
class AccessTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls): cls.key=rsa.generate_private_key(public_exponent=65537,key_size=2048)
    def setUp(self):
        self.config=dict(team='test.cloudflareaccess.com',aud='phone-app',email='friend@example.invalid',expires=time.time()+300)
        pub=self.key.public_key().public_numbers();self.verifier=AccessVerifier()
        self.verifier.keys[self.config['team']]=(time.time()+60,[dict(kid='test',kty='RSA',n=field(pub.n),e=field(pub.e))])
    def token(self,**changes):
        payload=dict(iss='https://test.cloudflareaccess.com',aud=['phone-app'],email='friend@example.invalid',exp=time.time()+60)
        payload.update(changes)
        text=b64(json.dumps(dict(alg='RS256',kid='test')).encode())+'.'+b64(json.dumps(payload).encode())
        return text+'.'+b64(self.key.sign(text.encode(),padding.PKCS1v15(),hashes.SHA256()))
    def testValidIdentity(self): self.assertTrue(self.verifier.verify(self.token(),self.config))
    def testWrongAudienceAndEmailAndIssuerAndExpiry(self):
        for changes in [dict(aud=['other']),dict(email='stranger@example.invalid'),dict(iss='https://evil.invalid'),dict(exp=time.time()-1)]:
            self.assertFalse(self.verifier.verify(self.token(**changes),self.config))
    def testSignatureAndCloudLeaseCannotBeBypassed(self):
        t=self.token();self.assertFalse(self.verifier.verify(t[:-8]+'AAAAAAAA',self.config))
        self.config['expires']=0;self.assertFalse(self.verifier.verify(t,self.config))
