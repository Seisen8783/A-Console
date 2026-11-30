import test from "node:test";
import assert from "node:assert/strict";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";
import { fileURLToPath } from "node:url";
import { b64, random } from "../src/crypto.mjs";
test("real Workers runtime instantiates SQLite Durable Object and persists invite", async () => {
  const enc = new TextEncoder(),
    rsa = await crypto.subtle.generateKey(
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
  jwk.kid = "runtime";
  const signing = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const mf = new Miniflare(
    convertV4MiniflareOptions({
      modules: ["worker.mjs", "crypto.mjs", "grants.mjs", "provision.mjs"].map(
        (name) => ({
          type: "ESModule",
          path: fileURLToPath(new URL("../src/" + name, import.meta.url)),
        }),
      ),
      modulesRoot: fileURLToPath(new URL("../src/", import.meta.url)),
      compatibilityDate: "2026-11-27",
      durableObjects: { GRANTS: { className: "FriendGrant", useSQLite: true } },
      bindings: {
        SERVICE_ORIGIN: "https://service.example.invalid",
        ACCESS_TEAM_DOMAIN: "test.cloudflareaccess.com",
        ACCESS_AUD: "control",
        ADMIN_EMAILS: "owner@example.invalid",
        INVITE_AES_KEY: random(),
        SIGNING_PRIVATE_JWK: JSON.stringify(
          await crypto.subtle.exportKey("jwk", signing.privateKey),
        ),
      },
      outboundService: () => Response.json({ keys: [jwk] }),
    }),
  );
  try {
    const h = b64(enc.encode(JSON.stringify({ alg: "RS256", kid: "runtime" }))),
      p = b64(
        enc.encode(
          JSON.stringify({
            iss: "https://test.cloudflareaccess.com",
            aud: ["control"],
            email: "owner@example.invalid",
            exp: Date.now() / 1000 + 300,
          }),
        ),
      ),
      token =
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
        );
    const r = await mf.dispatchFetch(
      "https://service.example.invalid/v1/admin/invitations",
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Cf-Access-Jwt-Assertion": token,
        },
        body: JSON.stringify({ email: "friend@example.invalid" }),
      },
    );
    assert.equal(r.status, 200, await r.clone().text());
    const value = await r.json();
    const query = await mf.dispatchFetch(
      "https://service.example.invalid/v1/admin/grants/" + value.grantId,
      { headers: { "Cf-Access-Jwt-Assertion": token } },
    );
    assert.equal(query.status, 200);
    assert.equal((await query.json()).state, "issued");
  } finally {
    await mf.dispose();
  }
});
