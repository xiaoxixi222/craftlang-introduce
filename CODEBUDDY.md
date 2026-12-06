# CODEBUDDY.md

This file provides guidance to CodeBuddy Code when working with code in this repository.

## Repository overview

This is a Windows/PowerShell deployment workspace, not an application monorepo. Three independent pieces share the directory:

- `index.html` — a self-contained (inline CSS/JS, no external assets) Chinese technical article about the CraftLang C → Minecraft datapack compiler. It has no absolute `/...` resource paths; that property is what makes subpath proxying safe.
- `worker/` — a Cloudflare Worker that reverse-proxies the page at `https://xlm321.dpdns.org/craftlang/` from `https://craftlang-tmp.pages.dev`. Pages custom domains only support hostnames, so a Worker Route is used for the subpath.
- `cf-speedtest-hosts/` — PowerShell tools that select fast Cloudflare Anycast IPs from `result.csv` and pin them via dev-sidecar's IP preset or the Windows hosts file.

There is no `package.json`, build step, linter, or test suite here. Do not invent npm scripts; verification is done with live `curl` requests against Cloudflare. The authoritative runbooks are `worker/README-部署.md` (deployment, verification, troubleshooting) and `cf-speedtest-hosts/README.md` (IP acceleration).

## Common commands

### Worker deployment and diagnostics

From PowerShell in `worker/`, with the four keys from the repo-root `.env` loaded into the process environment (`CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_ZONE_ID`, `CF_ZONE_NAME`):

```powershell
Set-Location 'E:\local_program\CraftLang\tmp\introduce\worker'
npx --no-install wrangler deploy          # uploads script + registers [[routes]]
npx --no-install wrangler tail craftlang-path-proxy
```

The full non-echoing `.env` loader is in `worker/README-部署.md` §1. Never print token values. `wrangler.toml` already contains the real `zone_id` and the single route `xlm321.dpdns.org/craftlang*`; the API-based route creation in §1 of that README is only a fallback — do not create the same pattern twice. Do **not** run `wrangler pages deploy`: the repo-root `.env` could be uploaded as a static asset.

### Endpoint verification (from README-部署.md §4)

```powershell
curl.exe -I "https://xlm321.dpdns.org/craftlang"          # expect 301 Location: /craftlang/
curl.exe -I "https://xlm321.dpdns.org/craftlang/"         # expect 200 + X-Craftlang-Proxy + Cache-Control: no-store
curl.exe -I "https://xlm321.dpdns.org/craftlang2"         # expect 404 (guard)
curl.exe -I "https://xlm321.dpdns.org/"                   # expect 522 with no X-Craftlang-Proxy header
```

After editing `index.html`, check that no absolute/external resources were introduced (zero output = safe):

```powershell
Select-String -Path 'E:\local_program\CraftLang\tmp\introduce\index.html' `
  -Pattern '(src|href)\s*=\s*["''](https?:)?//', '(src|href)\s*=\s*["'']/', 'url\(["'']?/'
```

`index.html` needs no build or dev server; it can be opened directly in a browser.

### IP pinning scripts

```powershell
Set-Location 'E:\local_program\CraftLang\tmp\introduce\cf-speedtest-hosts'
.\dev-sidecar-preset.ps1                                   # preview only
.\dev-sidecar-preset.ps1 -Action Apply                     # quit dev-sidecar first
.\dev-sidecar-preset.ps1 -Action Status
.\dev-sidecar-preset.ps1 -Action Disable
.\update-hosts.ps1 -Action Preview                         # default action
.\dash-access.ps1 -Action Enable -IP 104.17.156.146        # requires admin
```

`-Action Apply`/`Disable` are the only mutating actions; hosts-file writes require an elevated PowerShell and flush DNS afterward. Both READMEs list the full parameter sets (`-Strategy Balanced|Speed|Latency|Multi`, `-Count`, `-Hosts`, `-IpOverride`).

## Architecture and cross-file behavior

### Request path through the Worker

`worker/src/index.js` is an ES-module Worker with a single default `fetch` export:

1. `path === '/craftlang'` → 301 to `/craftlang/` + query, with `X-Craftlang-Proxy`.
2. Anything not starting with `/craftlang/` → 404. This is why the route pattern must be `craftlang*` (not `craftlang/*`) and why `/craftlang2` is rejected.
3. Otherwise `/craftlang/xxx` maps to upstream `/xxx`, preserving the query string.
4. Request forwarding deletes `host` and `content-length`, uses `redirect: 'manual'`, and streams the body for non-GET/HEAD requests.
5. Upstream 3xx responses pass through `rewriteLocation`, which prefixes relative and same-origin Locations with `/craftlang`, leaves external/protocol-relative ones alone, and avoids double-prefixing.
6. Responses lose `content-encoding` and `content-length` (Workers already decompress), get `Cache-Control: no-store` and the `X-Craftlang-Proxy` marker.

`worker/wrangler.toml` pins the worker name `craftlang-path-proxy`, entry `src/index.js`, `compatibility_date`, and the one route with its `zone_id`. Deploying the script and registering the route happen together. The root A record for `xlm321.dpdns.org` is a placeholder `192.0.2.1` with `proxied: true`, so root `/` returning 522 is expected and must not be "fixed" by broadening the proxy.

### IP selection and pinning

`cf-speedtest-hosts/result.csv` is CloudflareSpeedTest output with a Chinese header: `IP 地址,已发送,已接收,丢包率,平均延迟,下载速度(MB/s),地区码`. Both `update-hosts.ps1` and `dev-sidecar-preset.ps1` parse columns 0/3/4/5/6, keep only rows with zero packet loss and positive speed, then apply the same strategies (`Balanced` = lowest latency among IPs within 90% of max speed, `Speed`, `Latency`, `Multi` = up to `-Count` IPs). `-IpOverride` bypasses selection.

Preferred target is dev-sidecar's `server.preSetIpList` in `%USERPROFILE%\.dev-sidecar\config.json`: dev-sidecar owns the system proxy, so Windows hosts entries are bypassed while it runs. `dev-sidecar-preset.ps1 -Action Apply/Disable` refuses to run while dev-sidecar is up; `update-hosts.ps1` and `dash-access.ps1` edit only their own START/END marker blocks, skip hostnames that already have foreign entries, back up to `cf-speedtest-hosts/backups/`, and flush DNS. Neither tool touches other dev-sidecar settings or unrelated hosts lines.

### Local state and safety

`.gitignore` excludes `.env`, `.env.*`, `.wrangler/`, `.workbuddy/`, and `cf-speedtest-hosts/backups/`. Keep it that way: the root `.env` holds Cloudflare credentials, and `worker/README-部署.md` documents required token scopes and the recovery path for DNS/routes. Version IDs and measured results in that README are dated snapshots, not live state — verify with `curl`/`wrangler tail` before relying on them.
