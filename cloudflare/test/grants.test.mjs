import test from "node:test";
import assert from "node:assert/strict";
import { GrantStore } from "../src/grants.mjs";
import {
  b64,
  digest,
  random,
  sealInvite,
  openInvite,
  verifyDevice,
} from "../src/crypto.mjs";
class Storage {
  constructor() {
    this.data = new Map();
    this.tail = Promise.resolve();
  }
  transaction(fn) {
    const job = this.tail.then(() => fn(this));
    this.tail = job.catch(() => {});
    return job;
  }
  async get(k) {
    return structuredClone(this.data.get(k));
  }
  async put(k, v) {
    this.data.set(k, structuredClone(v));
  }
}
async function keys() {
  const k = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  return {
    privateKey: k.privateKey,
    publicKey: await crypto.subtle.exportKey("jwk", k.publicKey),
  };
}
async function sign(k, s) {
  return b64(
    await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      k,
      new TextEncoder().encode(s),
    ),
  );
}
async function setup() {
  const g = new GrantStore(new Storage()),
    k = await keys(),
    id = crypto.randomUUID(),
    secret = random(),
    verifier = random();
  await g.execute("issue", {
    id,
    email: "friend@example.invalid",
    secret,
    expires: Date.now() / 1000 + 600,
  });
  const { code } = await g.execute("authorize", {
    email: "friend@example.invalid",
    secret,
    publicKey: k.publicKey,
    challenge: await digest(verifier),
  });
  return { g, k, id, secret, verifier, code };
}
test("encrypted signed invitation hides identity and rejects tampering", async () => {
  const k = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const env = {
    INVITE_AES_KEY: random(),
    SIGNING_PRIVATE_JWK: JSON.stringify(
      await crypto.subtle.exportKey("jwk", k.privateKey),
    ),
  };
  const p = {
    id: crypto.randomUUID(),
    email: "friend@example.invalid",
    secret: random(),
    exp: Date.now() / 1000 + 60,
  };
  const t = await sealInvite(p, env);
  assert(!t.includes(p.email));
  assert.deepEqual(await openInvite(t, env), p);
  await assert.rejects(openInvite(t.slice(0, -4) + "AAAA", env));
});
test("invitation is single-use even under concurrent exchange", async () => {
  const { g, k, id, verifier, code } = await setup(),
    signature = await sign(k.privateKey, `${id}.${code}.${verifier}`);
  const results = await Promise.allSettled([
    g.execute("exchange", { code, verifier, signature }),
    g.execute("exchange", { code, verifier, signature }),
  ]);
  assert.equal(results.filter((r) => r.status === "fulfilled").length, 1);
});
test("a second Mac cannot redeem with a copied file", async () => {
  const { g, id, verifier, code } = await setup(),
    other = await keys();
  await assert.rejects(
    g.execute("exchange", {
      code,
      verifier,
      signature: await sign(other.privateKey, `${id}.${code}.${verifier}`),
    }),
  );
});
test("wrong email and wrong PKCE verifier fail", async () => {
  const { g, k, id, secret, code } = await setup();
  await assert.rejects(
    g.execute("authorize", {
      email: "stranger@example.invalid",
      secret,
      publicKey: k.publicKey,
      challenge: await digest(random()),
    }),
  );
  await assert.rejects(
    g.execute("exchange", { code, verifier: random(), signature: "bad" }),
  );
});
test("refresh proof is non-replayable and revocation denies access", async () => {
  const { g, k, id, verifier, code } = await setup();
  await g.execute("exchange", {
    code,
    verifier,
    signature: await sign(k.privateKey, `${id}.${code}.${verifier}`),
  });
  const timestamp = Math.floor(Date.now() / 1000),
    clientNonce = random();
  const { nonce } = await g.execute("challenge", {
      timestamp,
      clientNonce,
      signature: await sign(
        k.privateKey,
        `${id}.challenge.${timestamp}.${clientNonce}`,
      ),
    }),
    signature = await sign(k.privateKey, `${id}.${nonce}`);
  await g.execute("prove", { nonce, signature });
  await assert.rejects(g.execute("prove", { nonce, signature }));
  await g.execute("revoke", {});
  await assert.rejects(g.execute("challenge", {}));
});
test("private-key material is rejected as device public key", async () => {
  const k = await keys();
  assert.equal(
    await verifyDevice({ ...k.publicKey, d: "secret" }, "message", "bad"),
    false,
  );
});
