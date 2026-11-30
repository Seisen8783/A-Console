import { digest, random, verifyDevice } from "./crypto.mjs";

export async function adminStore(storage, op, b) {
  return storage.transaction(async (tx) => {
    const now = Date.now() / 1000;
    const state = (await tx.get("admin")) || {
      tickets: {},
      sessions: {},
      used: {},
    };
    for (const name of ["tickets", "sessions", "used"]) {
      for (const [key, expiry] of Object.entries(state[name]))
        if (expiry <= now) delete state[name][key];
    }
    let result;
    if (op === "admin-ticket") {
      if (
        state.used[b.nonce] ||
        Object.keys(state.tickets).length >= 32 ||
        Object.keys(state.used).length >= 512
      )
        throw Error("Try later");
      state.used[b.nonce] = now + 120;
      const ticket = random();
      state.tickets[await digest(ticket)] = now + 60;
      result = { ticket };
    } else if (op === "admin-redeem") {
      const key = await digest(b.ticket || "");
      if (!state.tickets[key]) throw Error("Expired");
      if (Object.keys(state.sessions).length >= 32)
        delete state.sessions[
          Object.keys(state.sessions).reduce((a, b) =>
            state.sessions[a] < state.sessions[b] ? a : b,
          )
        ];
      delete state.tickets[key];
      const token = random();
      state.sessions[await digest(token)] = now + 8 * 3600;
      result = { token };
    } else if (op === "admin-check") {
      if (!state.sessions[await digest(b.token || "")])
        throw Error("Unauthorized");
      result = { ok: true };
    } else throw Error("Unsupported");
    await tx.put("admin", state);
    return result;
  });
}
async function store(env, op, b) {
  const target = env.GRANTS.get(env.GRANTS.idFromName("administrator"));
  const response = await target.fetch("https://internal/" + op, {
    method: "POST",
    body: JSON.stringify(b),
  });
  if (!response.ok) throw Error("Administrator session rejected");
  return response.json();
}
export async function adminTicket(env, b) {
  const now = Date.now() / 1000;
  if (
    !Number.isInteger(b.timestamp) ||
    Math.abs(now - b.timestamp) > 60 ||
    !/^[A-Za-z0-9_-]{43}$/.test(b.nonce || "")
  )
    throw Error("Administrator Mac not registered");
  let key;
  if (env.ADMIN_PUBLIC_JWK) key = JSON.parse(env.ADMIN_PUBLIC_JWK);
  else if (/^[a-f0-9-]{36}$/.test(env.ADMIN_GRANT_ID || "")) {
    const target = env.GRANTS.get(env.GRANTS.idFromName(env.ADMIN_GRANT_ID));
    const result = await target.fetch("https://internal/bound-key", {
      method: "POST",
      body: "{}",
    });
    if (!result.ok) throw Error("Administrator grant unavailable");
    key = (await result.json()).key;
  } else throw Error("Administrator Mac not registered");
  if (
    !(await verifyDevice(
      key,
      `aconsole.admin.v1.${b.timestamp}.${b.nonce}`,
      b.signature,
    ))
  )
    throw Error("Administrator rejected");
  return store(env, "admin-ticket", b);
}
export async function redeemAdmin(env, b) {
  if (!/^[A-Za-z0-9_-]{43}$/.test(b.ticket || ""))
    throw Error("Invalid ticket");
  return store(env, "admin-redeem", b);
}
export async function adminIdentity(request, env) {
  const cookies = (request.headers.get("Cookie") || "")
    .split(";")
    .map((x) => x.trim())
    .filter((x) => x.startsWith("__Host-ac-admin="));
  if (cookies.length !== 1) throw Error("Open administrator page from the Mac");
  const token = cookies[0].slice("__Host-ac-admin=".length);
  if (!/^[A-Za-z0-9_-]{43}$/.test(token))
    throw Error("Invalid administrator session");
  await store(env, "admin-check", { token });
  return { email: (env.ADMIN_EMAILS || "").split(",")[0].trim().toLowerCase() };
}
export const adminHTML = `<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>A Console 好友管理</title><body style="font:18px system-ui;max-width:680px;margin:60px auto;padding:24px"><h1>好友邀请</h1><p>请从 Mac 应用的“管理好友”打开此页，不需要邮箱验证码。邮箱仅用作好友备注，不验证邮箱归属。</p><form id="issue"><p><input id="email" type="email" required placeholder="好友邮箱（备注）"></p><p><input id="name" maxlength="80" placeholder="配置名称"></p><button>导出加密邀请</button></form><p><input id="grant" placeholder="授权编号"></p><button id="inspect">查询授权</button><button id="revoke">撤销授权</button><p id="status" role="status"></p><script src="/admin.js"></script></body></html>`;
export const adminJS = `const q=id=>document.getElementById(id);async function api(path,body){const r=await fetch(path,{method:body?'POST':'GET',headers:body?{'Content-Type':'application/json'}:{},body:body?JSON.stringify(body):undefined,cache:'no-store'});const v=await r.json();if(!r.ok)throw Error('管理员授权已过期，请从 Mac 应用重新打开');return v;}
const p=new URLSearchParams(location.hash.slice(1));history.replaceState(null,'',location.pathname);const ready=p.has('ticket')?api('/v2/admin/redeem',{ticket:p.get('ticket')}):Promise.resolve();ready.then(()=>q('status').textContent=p.has('ticket')?'管理员已验证':'请从 Mac 应用打开此页').catch(e=>q('status').textContent=e.message);
q('issue').onsubmit=async e=>{e.preventDefault();try{await ready;const v=await api('/v1/admin/invitations',{email:q('email').value,displayName:q('name').value||'好友远程服务'}),url=URL.createObjectURL(new Blob([JSON.stringify(v.file)],{type:'application/octet-stream'})),a=document.createElement('a');a.href=url;a.download='AConsole-friend.acfriend';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);q('grant').value=v.grantId;q('status').textContent='已导出，邀请 72 小时有效，绑定首台 Mac。请保留授权编号。';}catch(e){q('status').textContent=e.message;}};
q('inspect').onclick=async()=>{try{const v=await api('/v1/admin/grants/'+encodeURIComponent(q('grant').value));q('status').textContent=v.email+' · '+v.state;}catch(e){q('status').textContent=e.message;}};
q('revoke').onclick=async()=>{if(!confirm('撤销后此 Mac 将不能使用你的公网服务，确认撤销？'))return;try{await api('/v1/admin/grants/'+encodeURIComponent(q('grant').value)+'/revoke',{});q('status').textContent='已撤销';}catch(e){q('status').textContent=e.message;}};`;
