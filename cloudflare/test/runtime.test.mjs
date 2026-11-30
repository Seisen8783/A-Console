import test from "node:test";
import assert from "node:assert/strict";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";
import { fileURLToPath } from "node:url";
import { b64, random } from "../src/crypto.mjs";
test("real Workers runtime: Mac admin ticket, secure session and SQLite invite persistence without Access", async () => {
  const owner = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const invitationKey = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const origin = "https://service.example.invalid";
  const mf = new Miniflare(
    convertV4MiniflareOptions({
      modules: [
        "worker.mjs",
        "crypto.mjs",
        "grants.mjs",
        "provision.mjs",
        "admin.mjs",
      ].map((name) => ({
        type: "ESModule",
        path: fileURLToPath(new URL("../src/" + name, import.meta.url)),
      })),
      modulesRoot: fileURLToPath(new URL("../src/", import.meta.url)),
      compatibilityDate: "2026-11-27",
      durableObjects: { GRANTS: { className: "FriendGrant", useSQLite: true } },
      bindings: {
        SERVICE_ORIGIN: origin,
        ADMIN_EMAILS: "owner@example.invalid",
        ADMIN_PUBLIC_JWK: JSON.stringify(
          await crypto.subtle.exportKey("jwk", owner.publicKey),
        ),
        INVITE_AES_KEY: random(),
        SIGNING_PRIVATE_JWK: JSON.stringify(
          await crypto.subtle.exportKey("jwk", invitationKey.privateKey),
        ),
      },
    }),
  );
  async function post(path, body, cookie) {
    return mf.dispatchFetch(origin + path, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Origin: origin,
        ...(cookie ? { Cookie: cookie } : {}),
      },
      body: JSON.stringify(body),
    });
  }
  try {
    const timestamp = Math.floor(Date.now() / 1000),
      nonce = random();
    const signature = b64(
      await crypto.subtle.sign(
        { name: "ECDSA", hash: "SHA-256" },
        owner.privateKey,
        new TextEncoder().encode(`aconsole.admin.v1.${timestamp}.${nonce}`),
      ),
    );
    const ticketResponse = await post("/v2/admin/session", {
      timestamp,
      nonce,
      signature,
    });
    assert.equal(ticketResponse.status, 200);
    const { ticket } = await ticketResponse.json();
    const redeemed = await post("/v2/admin/redeem", { ticket });
    assert.equal(redeemed.status, 200);
    const cookie = redeemed.headers.get("Set-Cookie").split(";")[0];
    const issued = await post(
      "/v1/admin/invitations",
      { email: "friend@example.invalid", displayName: "Runtime" },
      cookie,
    );
    assert.equal(issued.status, 200);
    const invitation = await issued.json();
    assert.equal(invitation.file.format, "aconsole.friend-profile");
    const inspected = await mf.dispatchFetch(
      origin + "/v1/admin/grants/" + invitation.grantId,
      { headers: { Cookie: cookie } },
    );
    assert.equal(inspected.status, 200);
    assert.equal((await inspected.json()).state, "issued");
    assert.equal(
      (
        await post("/v1/admin/invitations", {
          email: "stranger@example.invalid",
        })
      ).status,
      403,
    );
  } finally {
    await mf.dispose();
  }
});
