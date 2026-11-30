// Generate invitation keys in memory and upload through stdin. Never write secret files.
import { spawnSync } from "node:child_process";
import { random } from "./src/crypto.mjs";

if (process.argv.length > 2) {
  console.error("Usage: node initialize-worker-secrets.mjs (run in cloudflare/)");
  process.exit(1);
}
function wrangler(args, input) {
  const result = spawnSync("npx", ["--no-install", "wrangler", ...args], {
    input,
    encoding: "utf8",
    timeout: 120000,
    maxBuffer: 1024 * 1024,
  });
  if (result.error || result.status !== 0) {
    throw Error("Worker Secrets operation failed. Check Wrangler authentication and deployment.");
  }
  return result.stdout;
}
const names = new Set(
  JSON.parse(wrangler(["secret", "list", "--format", "json"]))
    .map((item) => item.name),
);
const secrets = {};
if (!names.has("INVITE_AES_KEY")) secrets.INVITE_AES_KEY = random();
if (!names.has("SIGNING_PRIVATE_JWK")) {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  secrets.SIGNING_PRIVATE_JWK = JSON.stringify(
    await crypto.subtle.exportKey("jwk", pair.privateKey),
  );
}
if (Object.keys(secrets).length) {
  wrangler(["secret", "bulk"], JSON.stringify(secrets));
  console.log("Missing invitation keys generated and stored directly in Worker Secrets.");
} else {
  console.log("Invitation keys already exist in Worker Secrets; preserved without rotation.");
}
