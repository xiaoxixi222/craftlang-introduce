# CODEBUDDY.md

This file provides guidance to CodeBuddy Code when working with code in this repository.

## Repository overview

This is a Windows/PowerShell deployment workspace, not an application monorepo. Three independent pieces share the directory:

- `index.html` — a self-contained (inline CSS/JS, no external assets) Chinese technical article about CraftLang, a C → Minecraft datapack compiler. The CraftLang source repository introduced by the article is the sibling checkout `../craftlang`; it is not part of this repository. The page has no absolute `/...` resource paths, which is what makes subpath proxying safe.
- `worker/` — a Cloudflare Worker that reverse-proxies the page at a configurable subpath (e.g. `https://<your-domain>/craftlang/`) from a Pages preview deployment. Pages custom domains only support hostnames, so a Worker Route is used for the subpath.
- `cf-speedtest-hosts/` — PowerShell tools that select fast Cloudflare Anycast IPs from `result.csv` and pin them via dev-sidecar's IP preset or the Windows hosts file.

There is no `package.json`, build step, linter, or test suite here. Do not invent npm scripts; verification is done with live `curl` requests against Cloudflare. The authoritative runbooks are `worker/README-部署.md` (deployment, verification, troubleshooting) and `cf-speedtest-hosts/README.md` (IP acceleration).

All commands below assume the current working directory is the repository root. Domain names, zone IDs and hostnames are placeholders — substitute your own before deploying. Never commit real credentials or account-specific identifiers.

## Common commands

### Worker deployment and diagnostics

With the four keys from the repo-root `.env` loaded into the process environment (`CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_ZONE_ID`, `CF_ZONE_NAME`):

```powershell
# From the repository root (the .env loader is in worker/README-部署.md §1):
Set-Location worker
npx --no-install wrangler deploy          # uploads script + registers [[routes]]
npx --no-install wrangler tail craftlang-path-proxy
```

The full non-echoing `.env` loader is in `worker/README-部署.md` §1. Never print token values. `wrangler.toml` ships with placeholder `zone_id` and route values; fill them in before deploying and keep exactly one route pattern (`<your-domain>/craftlang*`). The API-based route creation in §1 of that README is only a fallback — do not create the same pattern twice. Do **not** run `wrangler pages deploy .` from the repo root: the root `.env` could be uploaded as a static asset. The GitHub Actions workflow only deploys a staged `dist/` containing `index.html`, which is safe.

### Pages deployment (GitHub Actions)

Pushing to `master` runs `.github/workflows/deploy-pages.yml`, which stages `index.html` into `dist/` and runs `wrangler pages deploy dist --project-name=craftlang-tmp --branch=master`. It needs the repository secrets `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` (set from the local `.env` via `gh secret set`). The root `.env` stays gitignored and must never be committed. Trigger a manual run with:

```bash
gh workflow run deploy-pages.yml --repo <owner>/craftlang-introduce
```

`npx --no-install` requires Node 22 / npm 10 / wrangler 4.x to be installed already; it deliberately fails instead of fetching packages.

### Endpoint verification (from README-部署.md §4)

Replace `<your-domain>` with the domain in your `wrangler.toml` route:

```powershell
curl.exe -I "https://<your-domain>/craftlang"          # expect 301 Location: /craftlang/
curl.exe -I "https://<your-domain>/craftlang/"         # expect 200 + X-Craftlang-Proxy + Cache-Control: no-store
curl.exe -I "https://<your-domain>/craftlang2"         # expect 404 (guard)
curl.exe -I "https://<your-domain>/"                   # expect 522 with no X-Craftlang-Proxy header
```

After editing `index.html`, check that no absolute/external **resources** were introduced (from the repository root):

```powershell
Select-String -Path 'index.html' `
  -Pattern '(src|href)\s*=\s*["''](https?:)?//', '(src|href)\s*=\s*["'']/', 'url\(["'']?/'
```

The article intentionally contains two `<a href="https://...">` navigation links (the online-reading badge and the footer link). Those two matches are expected and safe — they are navigation, not resource loads. Any other match indicates an external or absolute resource that would break subpath proxying.

`index.html` needs no build or dev server; it can be opened directly in a browser.

### IP pinning scripts

```powershell
Set-Location cf-speedtest-hosts
.\dev-sidecar-preset.ps1                                   # preview only (default)
.\dev-sidecar-preset.ps1 -Action Apply                     # quit dev-sidecar first
.\dev-sidecar-preset.ps1 -Action Status
.\dev-sidecar-preset.ps1 -Action Disable
.\update-hosts.ps1 -Action Preview                         # default action
.\dash-access.ps1 -Action Enable                           # requires admin; pins dash.cloudflare.com
```

Mutating actions differ per script: `dev-sidecar-preset.ps1` and `update-hosts.ps1` write only on `-Action Apply`/`Disable`; `dash-access.ps1` writes on `-Action Enable`/`Disable` (it has no `Apply`/`Preview`). `Preview` and `Status` are read-only. Hosts-file writes require an elevated PowerShell and flush DNS afterward. Both READMEs list the full parameter sets (`-Strategy Balanced|Speed|Latency|Multi`, `-Count`, `-Hosts`, `-IpOverride`, plus `-CsvPath` and `-ConfigPath`).

## Architecture and cross-file behavior

### Request path through the Worker

`worker/src/index.js` is an ES-module Worker with a single default `fetch` export:

1. `path === '/craftlang'` → 301 to `/craftlang/` + query, with `X-Craftlang-Proxy`.
2. Anything not starting with `/craftlang/` → 404. This is why the route pattern must be `craftlang*` (not `craftlang/*`) and why `/craftlang2` is rejected.
3. Otherwise `/craftlang/xxx` maps to upstream `/xxx`, preserving the query string.
4. Request forwarding deletes `host` and `content-length`, uses `redirect: 'manual'`, and streams the body for non-GET/HEAD requests.
5. Upstream 3xx responses pass through `rewriteLocation`, which prefixes relative and same-origin Locations with `/craftlang`, leaves external/protocol-relative ones alone, and avoids double-prefixing.
6. Responses lose `content-encoding` and `content-length` (Workers already decompress), get `Cache-Control: no-store` and the `X-Craftlang-Proxy` marker.

`worker/wrangler.toml` pins the worker name `craftlang-path-proxy`, entry `src/index.js`, `compatibility_date`, and one route with a `zone_id`. Both the route hostname and `zone_id` are placeholders in this public repository; deploying the script and registering the route happen together once they are filled in. The root A record for the target domain is a placeholder `192.0.2.1` with `proxied: true`, so root `/` returning 522 is expected and must not be "fixed" by broadening the proxy.

### IP selection and pinning

`cf-speedtest-hosts/result.csv` is CloudflareSpeedTest output with a Chinese header: `IP 地址,已发送,已接收,丢包率,平均延迟,下载速度(MB/s),地区码`. Both `update-hosts.ps1` and `dev-sidecar-preset.ps1` parse columns 0/3/4/5/6, keep only rows with zero packet loss and positive speed, then apply the same strategies (`Balanced` = lowest latency among IPs within 90% of max speed, `Speed`, `Latency`, `Multi` = up to `-Count` IPs). `-IpOverride` bypasses selection. The default `-Hosts` values are `dash.cloudflare.com` plus a placeholder custom hostname — override `-Hosts` with your own.

Preferred target is dev-sidecar's `server.preSetIpList` in `%USERPROFILE%\.dev-sidecar\config.json`: dev-sidecar owns the system proxy, so Windows hosts entries are bypassed while it runs. `dev-sidecar-preset.ps1 -Action Apply/Disable` refuses to run while dev-sidecar is up; `update-hosts.ps1` and `dash-access.ps1` edit only their own START/END marker blocks, skip hostnames that already have foreign entries, back up to `cf-speedtest-hosts/backups/`, and flush DNS. Neither tool touches other dev-sidecar settings or unrelated hosts lines.

### Local state and safety

`.gitignore` excludes `.env`, `.env.*`, `.wrangler/`, `.workbuddy/`, and `cf-speedtest-hosts/backups/`. Keep it that way: the root `.env` holds Cloudflare credentials, and `worker/README-部署.md` documents required token scopes and the recovery path for DNS/routes. Measured results and version IDs are historical snapshots, not live state — verify with `curl`/`wrangler tail` before relying on them, and do not add account-specific IDs to this repository.
