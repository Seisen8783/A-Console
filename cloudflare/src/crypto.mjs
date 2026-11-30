const enc = new TextEncoder(),
  dec = new TextDecoder();
export const b64 = (data) =>
  btoa(String.fromCharCode(...new Uint8Array(data)))
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/=+$/, "");
export function unb64(s) {
  if (typeof s !== "string" || s.length > 196608 || !/^[A-Za-z0-9_-]*$/.test(s))
    throw Error("Invalid encoding");
  return Uint8Array.from(
    atob(s.replaceAll("-", "+").replaceAll("_", "/")),
    (c) => c.charCodeAt(0),
  );
}
export const random = () => b64(crypto.getRandomValues(new Uint8Array(32)));
export async function digest(s) {
  return b64(await crypto.subtle.digest("SHA-256", enc.encode(s)));
}
export async function signKey(jwk, usage) {
  return crypto.subtle.importKey(
    "jwk",
    jwk,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    [usage],
  );
}
export async function verifyDevice(jwk, message, signature) {
  try {
    if (jwk.kty !== "EC" || jwk.crv !== "P-256" || jwk.d) return false;
    const key = await signKey(jwk, "verify");
    return await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      unb64(signature),
      enc.encode(message),
    );
  } catch {
    return false;
  }
}
export async function sealInvite(payload, env) {
  const secret = unb64(env.INVITE_AES_KEY);
  if (secret.length !== 32) throw Error("Invalid server key");
  const key = await crypto.subtle.importKey("raw", secret, "AES-GCM", false, [
    "encrypt",
  ]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt(
    {
      name: "AES-GCM",
      iv,
      additionalData: enc.encode("aconsole.friend-profile:1"),
    },
    key,
    enc.encode(JSON.stringify(payload)),
  );
  const head = b64(
    enc.encode(
      JSON.stringify({ alg: "ES256", kid: "invite-v1", typ: "ACFRIEND" }),
    ),
  );
  const body = b64(
    enc.encode(JSON.stringify({ iv: b64(iv), ciphertext: b64(ct) })),
  );
  const input = head + "." + body;
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    await signKey(JSON.parse(env.SIGNING_PRIVATE_JWK), "sign"),
    enc.encode(input),
  );
  return input + "." + b64(signature);
}
export async function openInvite(token, env) {
  if (typeof token !== "string" || token.length > 131072)
    throw Error("Invalid invite");
  const parts = token.split(".");
  if (parts.length !== 3) throw Error("Invalid invite");
  const h = JSON.parse(dec.decode(unb64(parts[0])));
  if (h.alg !== "ES256" || h.typ !== "ACFRIEND" || h.kid !== "invite-v1")
    throw Error("Invalid invite");
  const jwk = JSON.parse(env.SIGNING_PRIVATE_JWK);
  delete jwk.d;
  delete jwk.key_ops;
  if (!(await verifyDevice(jwk, parts[0] + "." + parts[1], parts[2])))
    throw Error("Invalid invite");
  const body = JSON.parse(dec.decode(unb64(parts[1]))),
    iv = unb64(body.iv);
  if (iv.length !== 12) throw Error("Invalid invite");
  const key = await crypto.subtle.importKey(
    "raw",
    unb64(env.INVITE_AES_KEY),
    "AES-GCM",
    false,
    ["decrypt"],
  );
  const clear = await crypto.subtle.decrypt(
    {
      name: "AES-GCM",
      iv,
      additionalData: enc.encode("aconsole.friend-profile:1"),
    },
    key,
    unb64(body.ciphertext),
  );
  const result = JSON.parse(dec.decode(clear));
  if (
    result.exp <= Date.now() / 1000 ||
    typeof result.id !== "string" ||
    typeof result.email !== "string" ||
    typeof result.secret !== "string"
  )
    throw Error("Invalid invite");
  return result;
}
export async function accessIdentity(request, env, fetcher = fetch) {
  const token = request.headers.get("Cf-Access-Jwt-Assertion");
  if (!token || token.length > 16384) throw Error("Unauthorized");
  const team = env.ACCESS_TEAM_DOMAIN;
  if (!/^[a-z0-9-]+\.cloudflareaccess\.com$/.test(team || ""))
    throw Error("Access not configured");
  const p = token.split(".");
  if (p.length !== 3) throw Error("Unauthorized");
  const h = JSON.parse(dec.decode(unb64(p[0]))),
    v = JSON.parse(dec.decode(unb64(p[1])));
  if (h.alg !== "RS256" || typeof h.kid !== "string")
    throw Error("Unauthorized");
  const now = Date.now() / 1000,
    aud = Array.isArray(v.aud) ? v.aud : [v.aud];
  if (
    v.iss !== "https://" + team ||
    !aud.includes(env.ACCESS_AUD) ||
    !Number.isFinite(v.exp) ||
    v.exp <= now ||
    v.iat > now + 30 ||
    v.nbf > now + 30 ||
    typeof v.email !== "string"
  )
    throw Error("Unauthorized");
  const response = await fetcher("https://" + team + "/cdn-cgi/access/certs");
  if (!response.ok) throw Error("Unauthorized");
  const keys = await response.json();
  const jwk = keys.keys?.find((k) => k.kid === h.kid && k.kty === "RSA");
  if (!jwk) throw Error("Unauthorized");
  const key = await crypto.subtle.importKey(
    "jwk",
    jwk,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  if (
    !(await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      key,
      unb64(p[2]),
      enc.encode(p[0] + "." + p[1]),
    ))
  )
    throw Error("Unauthorized");
  return { email: v.email.toLowerCase(), expires: v.exp };
}
