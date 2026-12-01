import { digest, random, verifyDevice } from "./crypto.mjs";
export class GrantStore {
  constructor(storage) {
    this.storage = storage;
  }
  async execute(op, b) {
    return this.storage.transaction(async (tx) => {
      const now = Date.now() / 1000;
      let g = await tx.get("grant");
      if (op === "issue") {
        if (g) throw Error("Already issued");
        g = {
          id: b.id,
          email: b.email,
          expires: b.expires,
          secretHash: await digest(b.secret),
          state: "issued",
        };
        await tx.put("grant", g);
        return { ok: true };
      }
      if (!g) throw Error("Unauthorized");
      if (op === "revoke") {
        g.state = "revoked";
        delete g.pending;
        delete g.challenge;
        await tx.put("grant", g);
        return { ok: true };
      }
      if (op === "inspect")
        return { id: g.id, email: g.email, state: g.state, expires: g.expires };
      if (g.state === "revoked") throw Error("Unauthorized");
      if (op === "bound-key") {
        if (g.state !== "bound") throw Error("Not bound");
        return { key: g.key };
      }
      if (op === "verify-bound") {
        if (g.state !== "bound" || g.key.x !== b.publicKey?.x || g.key.y !== b.publicKey?.y)
          throw Error("Another Mac owns this grant");
        return { id: g.id, state: g.state };
      }
      if (op === "reuse") {
        if (g.state === "merged" || g.state === "bound") {
          if (g.key.x !== b.publicKey?.x || g.key.y !== b.publicKey?.y ||
              (g.canonicalId || g.id) !== b.canonicalId) throw Error("Binding conflict");
        } else {
          if (g.state !== "issued" || g.expires <= now || g.email !== b.email ||
              g.secretHash !== await digest(b.secret)) throw Error("Invalid invitation");
          g.state = "merged"; g.key = b.publicKey; g.canonicalId = b.canonicalId;
          delete g.secretHash; delete g.pending;
          await tx.put("grant", g);
        }
        return { id: b.canonicalId, state: "bound", reused: true };
      }
      if (op === "bind") {
        if (g.state === "bound") {
          if (g.key.x !== b.publicKey.x || g.key.y !== b.publicKey.y)
            throw Error("Another Mac owns this grant");
          return { id: g.id, state: "bound" };
        }
        if (
          g.state !== "issued" ||
          g.expires <= now ||
          g.email !== b.email ||
          g.secretHash !== (await digest(b.secret))
        )
          throw Error("Invalid invitation");
        g.state = "bound";
        g.key = b.publicKey;
        delete g.secretHash;
        delete g.pending;
        await tx.put("grant", g);
        return { id: g.id, state: "bound" };
      }
      if (op === "authorize") {
        if (
          g.state !== "issued" ||
          g.expires <= now ||
          g.email !== b.email ||
          g.secretHash !== (await digest(b.secret))
        )
          throw Error("Unauthorized");
        if (
          !b.publicKey ||
          b.publicKey.kty !== "EC" ||
          b.publicKey.crv !== "P-256" ||
          b.publicKey.d ||
          !/^[A-Za-z0-9_-]{43}$/.test(b.publicKey.x || "") ||
          !/^[A-Za-z0-9_-]{43}$/.test(b.publicKey.y || "") ||
          !/^[A-Za-z0-9_-]{43}$/.test(b.challenge || "")
        )
          throw Error("Invalid key");
        const code = random();
        g.pending = {
          codeHash: await digest(code),
          challenge: b.challenge,
          key: b.publicKey,
          expires: now + 300,
        };
        await tx.put("grant", g);
        return { code };
      }
      if (op === "exchange") {
        const p = g.pending;
        if (
          g.state !== "issued" ||
          g.expires <= now ||
          !p ||
          p.expires <= now ||
          p.codeHash !== (await digest(b.code)) ||
          p.challenge !== (await digest(b.verifier)) ||
          !(await verifyDevice(
            p.key,
            `${g.id}.${b.code}.${b.verifier}`,
            b.signature,
          ))
        )
          throw Error("Unauthorized");
        g.state = "bound";
        g.key = p.key;
        delete g.pending;
        delete g.secretHash;
        await tx.put("grant", g);
        return { id: g.id, state: "bound" };
      }
      if (g.state !== "bound") throw Error("Unauthorized");
      if (op === "challenge") {
        if (
          !Number.isInteger(b.timestamp) ||
          Math.abs(now - b.timestamp) > 60 ||
          typeof b.clientNonce !== "string" ||
          !/^[A-Za-z0-9_-]{43}$/.test(b.clientNonce) ||
          !(await verifyDevice(
            g.key,
            `${g.id}.challenge.${b.timestamp}.${b.clientNonce}`,
            b.signature,
          ))
        )
          throw Error("Unauthorized");
        if (g.challenge?.requestId === b.clientNonce)
          return { nonce: g.challenge.nonce };
        if (g.usedChallenge === b.clientNonce) throw Error("Unauthorized");
        const nonce = random();
        g.challenge = { nonce, requestId: b.clientNonce, expires: now + 60 };
        await tx.put("grant", g);
        return { nonce };
      }
      if (op === "prove" || op === "verify-runtime") {
        const c = g.challenge;
        if (
          !c ||
          c.expires <= now ||
          c.nonce !== b.nonce ||
          !(await verifyDevice(g.key, `${g.id}.${b.nonce}`, b.signature))
        )
          throw Error("Unauthorized");
        if (op === "verify-runtime") return { ok: true };
        g.usedChallenge = c.requestId;
        delete g.challenge;
        await tx.put("grant", g);
        return { id: g.id, email: g.email, state: g.state };
      }
      throw Error("Unsupported operation");
    });
  }
}
