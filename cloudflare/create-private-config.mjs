// Generates local-only secrets; never prints secret values and never modifies Cloudflare.
import { writeFile, mkdir } from "node:fs/promises";
import { resolve, dirname } from "node:path";
import { random } from "./src/crypto.mjs";
const target = process.argv[2];
if (!target) {
  console.error(
    "Usage: node create-private-config.mjs /absolute/private/path/secrets.json",
  );
  process.exit(1);
}
if (!target.startsWith("/")) throw Error("Use an absolute private output path");
const pair = await crypto.subtle.generateKey(
  { name: "ECDSA", namedCurve: "P-256" },
  true,
  ["sign", "verify"],
);
const config = {
  SERVICE_ORIGIN: "",
  ACCESS_TEAM_DOMAIN: "",
  ACCESS_AUD: "",
  ADMIN_EMAILS: "",
  INVITE_AES_KEY: random(),
  SIGNING_PRIVATE_JWK: JSON.stringify(
    await crypto.subtle.exportKey("jwk", pair.privateKey),
  ),
  CF_API_TOKEN: "",
  CF_ACCOUNT_ID: "",
  CF_ZONE_ID: "",
  REMOTE_ZONE_DOMAIN: "",
};
await mkdir(dirname(resolve(target)), { recursive: true, mode: 0o700 });
await writeFile(target, JSON.stringify(config, null, 2) + "\n", {
  flag: "wx",
  mode: 0o600,
});
console.log(
  "Private configuration created. Fill deployment settings locally; do not commit or send this file.",
);
