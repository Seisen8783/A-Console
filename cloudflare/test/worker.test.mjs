import test from "node:test";
import assert from "node:assert/strict";
import worker, { FriendGrant } from "../src/worker.mjs";
import { b64, digest, random } from "../src/crypto.mjs";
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
const enc = new TextEncoder();
async function setup() {
  const signing = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const rsa = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"],
  );
  const jwk = await crypto.subtle.exportKey("jwk", rsa.publicKey);
  jwk.kid = "test-key";
  const env = {
    ALLOW_LEGACY_ACCESS: "1",
    SERVICE_ORIGIN: "https://service.example.invalid",
    ACCESS_TEAM_DOMAIN: "test.cloudflareaccess.com",
    ACCESS_AUD: "control-app",
    ADMIN_EMAILS: "owner@example.invalid",
    INVITE_AES_KEY: random(),
    SIGNING_PRIVATE_JWK: JSON.stringify(
      await crypto.subtle.exportKey("jwk", signing.privateKey),
    ),
    CF_ACCOUNT_ID: "a".repeat(32),
    CF_ZONE_ID: "b".repeat(32),
    CF_API_TOKEN: "fake-only",
    REMOTE_ZONE_DOMAIN: "web.service.example.invalid",
  };
  const objects = new Map();
  env.GRANTS = {
    idFromName: (x) => x,
    get: (id) => ({
      fetch: async (url, init) => {
        if (!objects.has(id))
          objects.set(id, new FriendGrant({ storage: new Storage() }, env));
        return objects.get(id).fetch(new Request(url, init));
      },
    }),
  };
  async function jwt(email) {
    const h = b64(
        enc.encode(JSON.stringify({ alg: "RS256", kid: "test-key" })),
      ),
      p = b64(
        enc.encode(
          JSON.stringify({
            iss: "https://test.cloudflareaccess.com",
            aud: ["control-app"],
            email,
            exp: Date.now() / 1000 + 300,
          }),
        ),
      );
    return (
      h +
      "." +
      p +
      "." +
      b64(
        await crypto.subtle.sign(
          "RSASSA-PKCS1-v1_5",
          rsa.privateKey,
          enc.encode(h + "." + p),
        ),
      )
    );
  }
  const previous = globalThis.fetch,
    calls = [];
  let app = null,
    policies = [],
    tunnel = null,
    dns = [],
    ingress = null;
  globalThis.fetch = async (url, options = {}) => {
    if (url === "https://test.cloudflareaccess.com/cdn-cgi/access/certs")
      return Response.json({ keys: [jwk] });
    const u = new URL(url),
      path = u.pathname,
      method = options.method || "GET",
      body = options.body ? JSON.parse(options.body) : null;
    calls.push([method, path]);
    let result;
    if (path.endsWith("/access/apps")) {
      if (method === "POST") {
        app = { ...body, id: "app-id", aud: "phone-aud" };
        result = app;
      } else result = app ? [app] : [];
    } else if (path.endsWith("/policies")) {
      if (method === "POST") {
        policies = [{ ...body, id: "policy" }];
        result = policies[0];
      } else result = policies;
    } else if (path.endsWith("/cfd_tunnel")) {
      if (method === "POST") {
        tunnel = { ...body, id: "tunnel-id" };
        result = tunnel;
      } else result = tunnel ? [tunnel] : [];
    } else if (path.endsWith("/configurations")) {
      ingress = body;
      result = body;
    } else if (path.endsWith("/dns_records")) {
      if (method === "POST") {
        dns = [{ ...body, id: "dns-id" }];
        result = dns[0];
      } else result = dns;
    } else if (path.endsWith("/token")) result = "fake-scoped-run-token";
    else if (path.endsWith("/connections") && method === "DELETE") result = {};
    else throw Error("Unexpected API call " + method + " " + url);
    return Response.json({ success: true, result });
  };
  async function call(path, body, email, extra = {}) {
    const headers = {};
    if (body) {
      headers["Content-Type"] = "application/json";
      headers.Origin = env.SERVICE_ORIGIN;
    }
    if (email) headers["Cf-Access-Jwt-Assertion"] = await jwt(email);
    Object.assign(headers, extra);
    return worker.fetch(
      new Request(env.SERVICE_ORIGIN + path, {
        method: body ? "POST" : "GET",
        headers,
        body: body ? JSON.stringify(body) : undefined,
      }),
      env,
    );
  }
  return {
    env,
    call,
    calls,
    restore: () => {
      globalThis.fetch = previous;
    },
    getIngress: () => ingress,
  };
}
async function sign(k, s) {
  return b64(
    await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      k,
      enc.encode(s),
    ),
  );
}
test("complete admin export, friend activation, bound runtime and revocation", async () => {
  const f = await setup();
  try {
    assert.equal(
      (
        await f.call(
          "/v1/admin/invitations",
          { email: "friend@example.invalid" },
          "stranger@example.invalid",
        )
      ).status,
      403,
    );
    const r = await f.call(
      "/v1/admin/invitations",
      { email: "friend@example.invalid" },
      "owner@example.invalid",
    );
    assert.equal(r.status, 200);
    const invitation = await r.json();
    assert(!JSON.stringify(invitation.file).includes("friend@example.invalid"));
    const device = await crypto.subtle.generateKey(
        { name: "ECDSA", namedCurve: "P-256" },
        true,
        ["sign", "verify"],
      ),
      publicKey = await crypto.subtle.exportKey("jwk", device.publicKey),
      verifier = random();
    const payload = {
      invitation: invitation.file.sealedInvitation,
      challenge: await digest(verifier),
      publicKey,
    };
    assert.equal(
      (await f.call("/v1/authorize", payload, "stranger@example.invalid"))
        .status,
      403,
    );
    const auth = await (
      await f.call("/v1/authorize", payload, "friend@example.invalid")
    ).json();
    const id = auth.grantId,
      signature = await sign(
        device.privateKey,
        `${id}.${auth.code}.${verifier}`,
      );
    assert.equal(
      (
        await f.call("/v1/exchange", {
          grantId: id,
          code: auth.code,
          verifier,
          signature,
        })
      ).status,
      200,
    );
    assert.equal(
      (
        await f.call("/v1/exchange", {
          grantId: id,
          code: auth.code,
          verifier,
          signature,
        })
      ).status,
      403,
    );
    const timestamp = Math.floor(Date.now() / 1000),
      clientNonce = random(),
      challenge = await (
        await f.call("/v1/challenge", {
          grantId: id,
          timestamp,
          clientNonce,
          signature: await sign(
            device.privateKey,
            `${id}.challenge.${timestamp}.${clientNonce}`,
          ),
        })
      ).json();
    const runtime = await f.call("/v1/refresh", {
      grantId: id,
      nonce: challenge.nonce,
      signature: await sign(device.privateKey, `${id}.${challenge.nonce}`),
      port: 49173,
    });
    assert.equal(runtime.status, 200);
    const value = await runtime.json();
    assert.equal(
      value.publicOrigin,
      `https://mac-${id}.web.service.example.invalid`,
    );
    assert.equal(
      f.getIngress().config.ingress[0].hostname,
      new URL(value.publicOrigin).hostname,
    );
    assert.equal(value.tunnelToken, "fake-scoped-run-token");
    assert.equal(value.email, "friend@example.invalid");
    const paths = f.calls.map((x) => x[1]);
    assert.equal(value.authMode, "pairing");
    assert.equal(
      paths.some((x) => x.includes("/access/apps")),
      false,
    );
    assert.equal(
      (
        await f.call(
          `/v1/admin/grants/${id}/revoke`,
          {},
          "owner@example.invalid",
        )
      ).status,
      200,
    );
    assert.deepEqual(f.getIngress(), {
      config: { ingress: [{ service: "http_status:404" }] },
    });
    assert.equal(
      (
        await f.call("/v1/challenge", {
          grantId: id,
          timestamp,
          clientNonce,
          signature,
        })
      ).status,
      403,
    );
  } finally {
    f.restore();
  }
});
test("forged Access email headers alone do not grant administrator access", async () => {
  const f = await setup();
  try {
    const req = new Request(
      f.env.SERVICE_ORIGIN + "/v1/admin/grants/" + crypto.randomUUID(),
      {
        headers: {
          "Cf-Access-Authenticated-User-Email": "owner@example.invalid",
        },
      },
    );
    assert.equal((await worker.fetch(req, f.env)).status, 403);
  } finally {
    f.restore();
  }
});

test("no-email administrator ticket and direct Mac activation reject replay and other Macs", async () => {
  const f = await setup();
  delete f.env.ALLOW_LEGACY_ACCESS;
  try {
    const owner = await crypto.subtle.generateKey(
      { name: "ECDSA", namedCurve: "P-256" },
      true,
      ["sign", "verify"],
    );
    f.env.ADMIN_PUBLIC_JWK = JSON.stringify(
      await crypto.subtle.exportKey("jwk", owner.publicKey),
    );
    assert.equal(
      (
        await f.call(
          "/v1/admin/invitations",
          { email: "x@example.invalid" },
          "owner@example.invalid",
        )
      ).status,
      403,
    );
    const timestamp = Math.floor(Date.now() / 1000),
      nonce = random(),
      proof = {
        timestamp,
        nonce,
        signature: await sign(
          owner.privateKey,
          `aconsole.admin.v1.${timestamp}.${nonce}`,
        ),
      };
    const ticketResponse = await f.call("/v2/admin/session", proof);
    assert.equal(ticketResponse.status, 200);
    const { ticket } = await ticketResponse.json();
    assert.equal((await f.call("/v2/admin/session", proof)).status, 403);
    const redeemed = await f.call("/v2/admin/redeem", { ticket });
    assert.equal(redeemed.status, 200);
    const cookie = redeemed.headers.get("Set-Cookie");
    assert.match(cookie, /Secure; HttpOnly; SameSite=Strict/);
    assert.equal((await f.call("/v2/admin/redeem", { ticket })).status, 403);
    const issued = await f.call(
      "/v1/admin/invitations",
      { email: "friend@example.invalid" },
      null,
      { Cookie: cookie.split(";")[0] },
    );
    assert.equal(issued.status, 200);
    const invitation = (await issued.json()).file;
    const mac = await crypto.subtle.generateKey(
      { name: "ECDSA", namedCurve: "P-256" },
      true,
      ["sign", "verify"],
    );
    async function activate(key) {
      const n = random(),
        t = Math.floor(Date.now() / 1000);
      return f.call("/v2/activate", {
        invitation: invitation.sealedInvitation,
        publicKey: await crypto.subtle.exportKey("jwk", key.publicKey),
        timestamp: t,
        nonce: n,
        signature: await sign(
          key.privateKey,
          `aconsole.activate.v2.${await digest(invitation.sealedInvitation)}.${t}.${n}`,
        ),
      });
    }
    const bound = await activate(mac);
    assert.equal(bound.status, 200);
    const id = (await bound.json()).id;
    assert.equal(
      (await activate(mac)).status,
      200,
      "same Mac recovers lost response",
    );
    delete f.env.ADMIN_PUBLIC_JWK;
    f.env.ADMIN_GRANT_ID = id;
    const migrationNonce = random(),
      migrationTime = Math.floor(Date.now() / 1000);
    assert.equal(
      (
        await f.call("/v2/admin/session", {
          timestamp: migrationTime,
          nonce: migrationNonce,
          signature: await sign(
            mac.privateKey,
            `aconsole.admin.v1.${migrationTime}.${migrationNonce}`,
          ),
        })
      ).status,
      200,
      "registered bound Mac can bootstrap administrator without email",
    );
    const stranger = await crypto.subtle.generateKey(
      { name: "ECDSA", namedCurve: "P-256" },
      true,
      ["sign", "verify"],
    );
    assert.equal((await activate(stranger)).status, 403);
    assert.equal(
      (
        await f.call(`/v1/admin/grants/${id}/revoke`, {}, null, {
          Cookie: cookie.split(";")[0],
        })
      ).status,
      200,
    );
    assert.equal((await activate(mac)).status, 403);
  } finally {
    f.restore();
  }
});
