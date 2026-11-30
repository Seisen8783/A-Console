import {
  accessIdentity,
  openInvite,
  sealInvite,
  random,
  digest,
  verifyDevice,
} from "./crypto.mjs";
import { provision, revokeResources } from "./provision.mjs";
import { GrantStore } from "./grants.mjs";
import {
  adminStore,
  adminTicket,
  redeemAdmin,
  adminIdentity,
  adminHTML,
  adminJS,
} from "./admin.mjs";
const response = (body, status = 200) =>
  Response.json(body, {
    status,
    headers: {
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      "Referrer-Policy": "no-referrer",
    },
  });
async function body(request) {
  if (
    request.headers.get("Content-Type") !== "application/json" ||
    !request.body
  )
    throw Error("JSON required");
  const reader = request.body.getReader();
  let size = 0,
    chunks = [];
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > 196608) throw Error("Too large");
      chunks.push(value);
    }
  } finally {
    await reader.cancel();
  }
  const data = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    data.set(chunk, offset);
    offset += chunk.length;
  }
  const b = JSON.parse(new TextDecoder().decode(data));
  if (!b || typeof b !== "object" || Array.isArray(b))
    throw Error("Invalid body");
  return b;
}
function validID(id) {
  return typeof id === "string" && /^[a-f0-9-]{36}$/.test(id);
}
function admin(identity, env) {
  return (env.ADMIN_EMAILS || "")
    .split(",")
    .map((x) => x.trim().toLowerCase())
    .includes(identity.email);
}
async function grant(env, id, op, b = {}) {
  if (!validID(id)) throw Error("Invalid grant");
  const target = env.GRANTS.get(env.GRANTS.idFromName(id));
  const r = await target.fetch("https://internal/" + op, {
    method: "POST",
    body: JSON.stringify(b),
  });
  if (!r.ok) throw Error("Unauthorized");
  return r.json();
}
export class FriendGrant {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    this.logic = new GrantStore(ctx.storage);
    this.provisioning = null;
  }
  async fetch(request) {
    try {
      const op = new URL(request.url).pathname.slice(1),
        b = await request.json();
      if (op.startsWith("admin-"))
        return response(await adminStore(this.ctx.storage, op, b));
      if (op === "runtime") {
        const g = await this.logic.execute("prove", b);
        if (this.provisioning)
          return response({ error: "Provisioning busy" }, 409);
        this.provisioning = provision(
          this.env,
          g,
          b.port,
          (await this.ctx.storage.get("resources")) || {},
          (r) => this.ctx.storage.put("resources", r),
        );
        try {
          const runtime = await this.provisioning;
          if ((await this.logic.execute("inspect", {})).state !== "bound")
            throw Error("Revoked");
          return response(runtime);
        } finally {
          this.provisioning = null;
        }
      }
      if (op === "revoke") {
        await this.logic.execute("revoke", {});
        if (this.provisioning) {
          try {
            await this.provisioning;
          } catch {}
        }
        await revokeResources(
          this.env,
          (await this.ctx.storage.get("resources")) || {},
        );
        return response({ ok: true });
      }
      return response(await this.logic.execute(op, b));
    } catch {
      return response({ error: "Request rejected" }, 403);
    }
  }
}
const page = (html) =>
  new Response(html, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Content-Security-Policy":
        "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
      "Referrer-Policy": "no-referrer",
    },
  });
export default {
  async fetch(request, env) {
    try {
      const u = new URL(request.url),
        path = u.pathname;
      if (u.protocol !== "https:")
        return response({ error: "HTTPS required" }, 400);
      if (env.SERVICE_ORIGIN !== u.origin)
        return response({ error: "Host rejected" }, 403);
      if (
        request.headers.has("Origin") &&
        request.headers.get("Origin") !== u.origin
      )
        return response({ error: "Origin rejected" }, 403);
      if (path === "/v1/exchange" && request.method === "POST") {
        const b = await body(request);
        if (
          typeof b.verifier !== "string" ||
          !/^[A-Za-z0-9_-]{43,128}$/.test(b.verifier) ||
          typeof b.code !== "string" ||
          b.code.length > 100
        )
          throw Error("Invalid exchange");
        return response(await grant(env, b.grantId, "exchange", b));
      }
      if (path === "/v1/challenge" && request.method === "POST") {
        const b = await body(request);
        return response(await grant(env, b.grantId, "challenge", b));
      }
      if (path === "/v1/refresh" && request.method === "POST") {
        const b = await body(request);
        return response(await grant(env, b.grantId, "runtime", b));
      }
      if (path === "/v2/activate" && request.method === "POST") {
        const b = await body(request),
          invite = await openInvite(b.invitation, env);
        if (
          !Number.isInteger(b.timestamp) ||
          Math.abs(Date.now() / 1000 - b.timestamp) > 60 ||
          !/^[A-Za-z0-9_-]{43}$/.test(b.nonce || "") ||
          !(await verifyDevice(
            b.publicKey,
            `aconsole.activate.v2.${await digest(b.invitation)}.${b.timestamp}.${b.nonce}`,
            b.signature,
          ))
        )
          throw Error("Invalid Mac proof");
        return response(
          await grant(env, invite.id, "bind", {
            email: invite.email,
            secret: invite.secret,
            publicKey: b.publicKey,
          }),
        );
      }
      if (path === "/v2/admin/session" && request.method === "POST")
        return response(await adminTicket(env, await body(request)));
      if (path === "/v2/admin/redeem" && request.method === "POST") {
        if (request.headers.get("Origin") !== u.origin)
          throw Error("Origin required");
        const { token } = await redeemAdmin(env, await body(request));
        return Response.json(
          { ok: true },
          {
            headers: {
              "Cache-Control": "no-store",
              "Set-Cookie": `__Host-ac-admin=${token}; Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=28800`,
            },
          },
        );
      }
      if (path === "/" && request.method === "GET")
        return Response.redirect(u.origin + "/admin", 302);
      if (path === "/admin" && request.method === "GET") return page(adminHTML);
      if (path === "/admin.js" && request.method === "GET")
        return new Response(adminJS, {
          headers: {
            "Content-Type": "text/javascript",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
          },
        });
      const identity =
        env.ALLOW_LEGACY_ACCESS === "1"
          ? await accessIdentity(request, env)
          : await adminIdentity(request, env);
      if (path === "/activate" && request.method === "GET")
        return page(
          `<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>A Console 好友激活</title><body style="font:18px system-ui;max-width:600px;margin:80px auto;padding:24px"><h1>绑定这台 Mac</h1><p>此邀请将绑定当前登录邮箱与发起请求的 Mac。换电脑需要重新邀请。</p><button id="activate">确认绑定</button><p id="status" role="status"></p><script src="/activate.js"></script></body></html>`,
        );
      if (path === "/activate.js" && request.method === "GET")
        return new Response(
          `const b=document.getElementById('activate'),s=document.getElementById('status'),p=new URLSearchParams(location.hash.slice(1));history.replaceState(null,'',location.pathname);b.onclick=async()=>{b.disabled=true;try{const r=await fetch('/v1/authorize',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({invitation:p.get('invitation'),challenge:p.get('challenge'),publicKey:JSON.parse(p.get('publicKey')),state:p.get('state')})});const v=await r.json();if(!r.ok)throw Error('无法领取，请确认邮箱与邀请有效期');const q=new URLSearchParams({code:v.code,state:p.get('state'),grantId:v.grantId});location.href='aconsole://activate?'+q;s.textContent='请返回 A Console 完成绑定';}catch(e){s.textContent=e.message;b.disabled=false;}};`,
          {
            headers: {
              "Content-Type": "text/javascript",
              "Cache-Control": "no-store",
              "X-Content-Type-Options": "nosniff",
            },
          },
        );
      if (path === "/v1/authorize" && request.method === "POST") {
        const b = await body(request),
          invite = await openInvite(b.invitation, env);
        if (invite.email !== identity.email) throw Error("Wrong email");
        const result = await grant(env, invite.id, "authorize", {
          email: identity.email,
          secret: invite.secret,
          publicKey: b.publicKey,
          challenge: b.challenge,
        });
        return response({ code: result.code, grantId: invite.id });
      }
      if (!admin(identity, env))
        return response({ error: "Administrator required" }, 403);
      if (path === "/v1/admin/invitations" && request.method === "POST") {
        const b = await body(request),
          email = String(b.email || "")
            .trim()
            .toLowerCase(),
          name = String(b.displayName || "好友远程服务").trim();
        if (
          !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ||
          email.length > 254 ||
          !name ||
          name.length > 80
        )
          throw Error("Invalid invitation");
        const id = crypto.randomUUID(),
          secret = random(),
          expires = Math.floor(Date.now() / 1000) + 72 * 3600;
        const token = await sealInvite(
          { id, email, secret, exp: expires },
          env,
        );
        await grant(env, id, "issue", { id, email, secret, expires });
        return response({
          grantId: id,
          file: {
            format: "aconsole.friend-profile",
            version: 1,
            displayName: name,
            enrollmentURL: u.origin + "/activate",
            sealedInvitation: token,
          },
        });
      }
      const match = path.match(
        /^\/v1\/admin\/grants\/([a-f0-9-]{36})(\/revoke)?$/,
      );
      if (match && request.method === (match[2] ? "POST" : "GET"))
        return response(
          await grant(env, match[1], match[2] ? "revoke" : "inspect"),
        );
      return response({ error: "Not found" }, 404);
    } catch {
      return response(
        {
          error:
            "Request rejected; verify identity, invitation and device binding",
        },
        403,
      );
    }
  },
};
