// All credentials stay server-side. Only the single tunnel's run token reaches its bound Mac.
export async function cf(env, path, method = "GET", body, fetcher = fetch) {
  if (!env.CF_API_TOKEN || !/^[a-f0-9]{32}$/.test(env.CF_ACCOUNT_ID || ""))
    throw Error("Provisioning not configured");
  const r = await fetcher("https://api.cloudflare.com/client/v4/" + path, {
    method,
    headers: {
      Authorization: "Bearer " + env.CF_API_TOKEN,
      "Content-Type": "application/json",
    },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(15000),
  });
  if (method === "DELETE" && r.status === 404) return null;
  const v = await r.json();
  if (!r.ok || v.success !== true) throw Error("Cloudflare operation failed");
  return v.result;
}
export async function list(env, path, fetcher) {
  let all = [];
  for (let page = 1; page <= 20; page++) {
    const rows = await cf(
      env,
      path + (path.includes("?") ? "&" : "?") + `per_page=50&page=${page}`,
      "GET",
      undefined,
      fetcher,
    );
    if (!Array.isArray(rows)) throw Error("Unexpected list");
    all.push(...rows);
    if (rows.length < 50) return all;
  }
  throw Error(
    "Resource list too large; use a dedicated account or narrower resource configuration",
  );
}
export async function provision(env, g, port, stored, save, fetcher = fetch) {
  if (
    !Number.isInteger(port) ||
    port < 1024 ||
    port > 65535 ||
    !/^[a-f0-9]{32}$/.test(env.CF_ZONE_ID || "") ||
    !/^[a-z0-9.-]+$/.test(env.REMOTE_ZONE_DOMAIN || "")
  )
    throw Error("Invalid provisioning configuration");
  const resources = { ...stored, dnsHost: `mac-${g.id}.${env.REMOTE_ZONE_DOMAIN}` },
    base = `accounts/${env.CF_ACCOUNT_ID}`,
    name = `A Console ${g.id}`,
    hostname = `mac-${g.id}.${env.REMOTE_ZONE_DOMAIN}`;
  // Browser control is authenticated at the Mac origin by explicit pairing approval.
  // Access apps are intentionally not created; remove legacy apps only after upgrading the Mac.
  if (!resources.tunnelId) {
    const tunnels = await list(
      env,
      `${base}/cfd_tunnel?name=ac-${g.id}&is_deleted=false`,
      fetcher,
    );
    const existing = tunnels.find((t) => t.name === `ac-${g.id}`);
    const t =
      existing ||
      (await cf(
        env,
        `${base}/cfd_tunnel`,
        "POST",
        { name: `ac-${g.id}`, config_src: "cloudflare" },
        fetcher,
      ));
    if (!t.id) throw Error("Missing tunnel id");
    resources.tunnelId = t.id;
    await save(resources);
  }
  await cf(
    env,
    `${base}/cfd_tunnel/${resources.tunnelId}/configurations`,
    "PUT",
    {
      config: {
        ingress: [
          { hostname, service: `http://127.0.0.1:${port}` },
          { service: "http_status:404" },
        ],
      },
    },
    fetcher,
  );
  const records = await list(
      env,
      `zones/${env.CF_ZONE_ID}/dns_records?name=${hostname}`,
      fetcher,
    ),
    target = resources.tunnelId + ".cfargotunnel.com";
  if (
    records.length &&
    !(
      records.length === 1 &&
      records[0].type === "CNAME" &&
      records[0].content === target &&
      records[0].proxied
    )
  )
    throw Error("DNS record collision");
  if (!records.length) {
    const dns = await cf(
      env,
      `zones/${env.CF_ZONE_ID}/dns_records`,
      "POST",
      { type: "CNAME", name: hostname, content: target, proxied: true, ttl: 1 },
      fetcher,
    );
    resources.dnsId = dns.id;
    resources.dnsHost = hostname;
    await save(resources);
  }
  if (!resources.dnsId) {
    resources.dnsId = records[0]?.id || resources.dnsId;
    resources.dnsHost = hostname;
    await save(resources);
  }
  const token = await cf(
    env,
    `${base}/cfd_tunnel/${resources.tunnelId}/token`,
    "GET",
    undefined,
    fetcher,
  );
  if (typeof token !== "string" || token.length > 16384)
    throw Error("Invalid tunnel token");
  return {
    publicOrigin: "https://" + hostname,
    authMode: "pairing",
    accessAud: "",
    accessTeamDomain: "",
    email: g.email,
    tunnelToken: token,
    leaseExpires: Math.floor(Date.now() / 1000) + 300,
  };
}
export async function revokeResources(env, resources, fetcher = fetch) {
  const base = `accounts/${env.CF_ACCOUNT_ID}`;
  // Clear ingress first, then disconnect connectors. Even a copied old run token no longer routes to the Mac.
  if (resources.tunnelId) {
    await cf(
      env,
      `${base}/cfd_tunnel/${resources.tunnelId}/configurations`,
      "PUT",
      { config: { ingress: [{ service: "http_status:404" }] } },
      fetcher,
    );
    await cf(
      env,
      `${base}/cfd_tunnel/${resources.tunnelId}/connections`,
      "DELETE",
      undefined,
      fetcher,
    );
  }
}

// Delete only resource IDs owned by this grant; tolerate already deleted resources on alarm retries.
export async function deleteResources(env, resources, fetcher = fetch) {
  const base = `accounts/${env.CF_ACCOUNT_ID}/cfd_tunnel`;
  let dnsId = resources.dnsId;
  if (!dnsId && resources.dnsHost && resources.tunnelId) {
    const records = await list(env, `zones/${env.CF_ZONE_ID}/dns_records?name=${resources.dnsHost}`, fetcher);
    const owned = records.filter(r => r.name === resources.dnsHost && r.type === "CNAME" && r.content === resources.tunnelId + ".cfargotunnel.com");
    for (const record of owned)
      await cf(env, `zones/${env.CF_ZONE_ID}/dns_records/${record.id}`, "DELETE", undefined, fetcher);
  }
  if (dnsId)
    await cf(env, `zones/${env.CF_ZONE_ID}/dns_records/${resources.dnsId}`, "DELETE", undefined, fetcher);
  if (resources.tunnelId) {
    await cf(env, `${base}/${resources.tunnelId}/connections`, "DELETE", undefined, fetcher);
    await cf(env, `${base}/${resources.tunnelId}`, "DELETE", undefined, fetcher);
  }
}
