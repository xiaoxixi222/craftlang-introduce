# CraftLang 路径代理部署说明

## 架构

```text
https://your-domain.example/craftlang*   ← 部署目标（把域名换成自己的）
        ↓ (Cloudflare Worker Route)
Worker: craftlang-path-proxy
        ↓ fetch
https://<your-project>.pages.dev/xxx
```

Pages Custom Domains 只支持 hostname，不支持子路径，所以这里用 Worker Route 做路径反代。

> **部署目标**：Worker 对外提供 `https://your-domain.example/craftlang/`。目标域名的根 A 记录用占位地址
> `192.0.2.1`（proxied=true，保留地址，流量由 CF 代理层处理）；只有当该记录**完全不存在**时才新增，
> 绝不覆盖已有记录（例如 MX/TXT 邮件记录）。根路径 `/` 因占位 IP 无源站返回 522，属正常且未被误代理。

## 前置条件

- Node 22 / npm 10 / wrangler 4.x（`npx --no-install wrangler`；不会联网补装依赖）。
- 仓库根目录 `.env`（已被 `.gitignore` 忽略，不要提交）含以下四行：
  - `CLOUDFLARE_API_TOKEN=...`
  - `CLOUDFLARE_ACCOUNT_ID=...`
  - `CLOUDFLARE_ZONE_ID=...`（目标域名所在 Zone）
  - `CF_ZONE_NAME=example`（Zone 名称，仅用于查询；按你的域名填写）
- Token 权限：`Workers Scripts:Edit`、`Workers Routes:Edit`、`Zone:Read`、`DNS:Edit`（DNS 记录补齐后不再需要 `DNS:Edit`）。
- 目标域名已在 Cloudflare 托管，根域 A 记录 `proxied: true`。

> **安全**：`.env` 绝不能提交到 Git、不能上传 Pages、不能贴进聊天或截图。本文档所有命令只按变量名引用，不回显密钥。

## 文件

- `src/index.js`：反代 Worker，含尾斜杠 301、路径映射、请求/响应头处理、Location 重写、无缓存。
- `wrangler.toml`：Worker 名、入口、路由 `your-domain.example/craftlang*`。`zone_id` 和路由域名均为占位符，部署前填入实际值；下方命令里的 `__ZONE_ID__` 替换是安全的空操作。

## 1. 部署

在 **PowerShell** 中整段执行（加载 `.env` → 替换占位符 → 部署，不打印密钥）：

```powershell
# 从仓库根目录执行
$envFile = Join-Path (Get-Location) '.env'
if (-not (Test-Path -LiteralPath $envFile)) { throw '.env 不存在' }
foreach ($line in (Get-Content -LiteralPath $envFile)) {
  $line = $line.Trim()
  if (-not $line -or $line.StartsWith('#')) { continue }
  $i = $line.IndexOf('=')
  if ($i -le 0) { continue }
  $key = $line.Substring(0, $i).Trim()
  $val = $line.Substring($i + 1).Trim().Trim('"', "'")
  Set-Item -Path "Env:$key" -Value $val
}
'CLOUDFLARE_API_TOKEN','CLOUDFLARE_ACCOUNT_ID','CLOUDFLARE_ZONE_ID','CF_ZONE_NAME' | ForEach-Object {
  '{0} = {1}' -f $_, $(if (Test-Path "Env:$_") { '<已设置>' } else { '<未设置>' })
}

if (-not $env:CLOUDFLARE_ZONE_ID) { throw 'CLOUDFLARE_ZONE_ID 未设置' }
# wrangler.toml 中的 zone_id / 路由域名为占位符；换 Zone 时手动改该文件即可。
# 不要用 Set-Content 回写 UTF-8 文件：Windows PowerShell 5.1 默认按 ANSI 写入会破坏非 ASCII 内容。

Set-Location 'worker'
npx --no-install wrangler deploy
```

`wrangler deploy` 会同时上传脚本并注册 `[[routes]]` 路由。

### 兜底：TOML 路由没生效时，用 API 建路由

先临时注释掉 `wrangler.toml` 里的 `[[routes]]` 两段并重新 deploy（只上传脚本），再执行：

```powershell
$json = '{"pattern":"your-domain.example/craftlang*","script":"craftlang-path-proxy"}'
curl.exe -sS -X POST "https://api.cloudflare.com/client/v4/zones/$env:CLOUDFLARE_ZONE_ID/workers/routes" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN" `
  -H "Content-Type: application/json" --data-raw $json
```

不要把同一 pattern 重复创建两次。

## 2. DNS 校验

```powershell
curl.exe -sS "https://api.cloudflare.com/client/v4/zones?name=$env:CF_ZONE_NAME" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN"
curl.exe -sS "https://api.cloudflare.com/client/v4/zones/$env:CLOUDFLARE_ZONE_ID/dns_records?name=your-domain.example" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN"
```

只有**完全没有**记录时才补占位 A 记录（`192.0.2.1` 是保留地址，流量由 CF 代理层处理），绝不覆盖已有记录：

```powershell
$body = '{"type":"A","name":"your-domain.example","content":"192.0.2.1","proxied":true,"ttl":1}'
curl.exe -sS -X POST "https://api.cloudflare.com/client/v4/zones/$env:CLOUDFLARE_ZONE_ID/dns_records" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN" `
  -H "Content-Type: application/json" --data-raw $body
```

## 3. 前端路径兼容

`index.html` 完全自包含（CSS/JS 全内联，无外部资源、无 `/xxx` 绝对根路径），无需改写。它刻意保留了两个指向在线版本的 `<a href="https://...">` 导航链接（首屏徽章与页脚），这类导航链接不参与资源加载，不影响反代。日后变更可用以下命令检查（从仓库根目录执行）：

```powershell
Select-String -Path 'index.html' `
  -Pattern '(src|href)\s*=\s*["''](https?:)?//', '(src|href)\s*=\s*["'']/', 'url\(["'']?/'
```

除上述两个导航链接外零输出即安全；若出现其他匹配（外部 CSS/JS/图片或绝对根路径），需改写后再部署。

## 4. 验收

把下面命令中的 `your-domain.example` 换成你的实际域名后执行（这些检查不需要 Token）：

```powershell
# 1) 无尾斜杠 -> 301 Location: /craftlang/ ；带 query 要保留
curl.exe -I "https://your-domain.example/craftlang"
curl.exe -I "https://your-domain.example/craftlang?a=1"

# 2) 正常页面 -> 200 + X-Craftlang-Proxy + Cache-Control: no-store
curl.exe -I "https://your-domain.example/craftlang/"

# 3) 内容与上游一致
curl.exe -sS "https://your-domain.example/craftlang/" | Select-String '<title>'
curl.exe -sS "https://<your-project>.pages.dev/"       | Select-String '<title>'

# 4) 前缀外路径 -> 404
curl.exe -I "https://your-domain.example/craftlang2"

# 5) 根路径不应被代理（占位 IP 无源站返回 522，但不应有 X-Craftlang-Proxy）
curl.exe -I "https://your-domain.example/"

# 6) 实时日志
Set-Location 'worker'
npx --no-install wrangler tail craftlang-path-proxy
```

**验收要点**：① 301 `Location: /craftlang/`（带 query 时保留）② 200 且 title 与上游一致 ③ 404 ④ 根路径 522 且无标记头。以本次实际 `curl` 输出为准；历史版本 ID 和旧实测值不代表当前状态。

## 5. 排障表

| 现象 | 可能原因 | 处理 |
|---|---|---|
| deploy 认证失败 | `.env` 未加载 / Token 过期 / 键名不符 | 重跑第 1 步加载；确认四个键名；绝不打印 Token |
| zone not found / 路由创建失败 | `zone_id` 错误；TOML 与 API 重复建路由 | 用第 2 节命令查正确 Zone；二选一建路由 |
| `/craftlang/` 返回 404 | DNS 未 proxied / 路由未生效 / 脚本未部署 | 检查 `proxied:true`；查 `workers/routes` 列表 |
| `/craftlang` 不跳转 | Worker 未部署 / 其他更具体路由抢占 | `wrangler tail`；确认只有一条 `/craftlang*` 路由 |
| 重定向循环 | Location 重写失效 / pattern 写成 `craftlang/*` | 确认 Worker 的 `redirect:'manual'` 与 `rewriteLocation`；pattern 用 `craftlang*` |
| 样式/脚本失效 | 页面引入了外部或绝对资源 | 跑第 3 节检查命令，改写资源路径 |
| 502 / 530 | DNS 未走 CF 代理 / 源站不可达 | 确认 A 记录 `proxied:true`；检查上游 Pages 部署 |
| 乱码 / 长度错误 | 压缩头与解压后 body 不一致 | 确认 Worker 删除了 `content-encoding`、`content-length` |

## 6. 安全提醒

- 不要在仓库根目录执行 `wrangler pages deploy .`，避免把根目录的 `.env` 上传成静态文件。GitHub Actions 只部署暂存的 `dist/`（仅含 `index.html`），是安全的。
- 不要将 Token、Zone ID、账号 ID、真实域名或诊断快照写入源码、前端、截图、聊天记录或 Git；公开仓库只保留占位符。
- `.gitignore` 已忽略 `.env`；部署脚本只读取变量值注入进程环境，不落屏。
