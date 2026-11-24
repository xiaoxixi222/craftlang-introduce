# CraftLang 路径代理部署说明

## 架构

```text
https://xlm321.dpdns.org/craftlang*   ← 当前生效（目标地址）
        ↓ (Cloudflare Worker Route)
Worker: craftlang-path-proxy
        ↓ fetch
https://craftlang-tmp.pages.dev/xxx
```

Pages Custom Domains 只支持 hostname，不支持子路径，所以这里用 Worker Route 做路径反代。

> **当前状态（2026-11-20）**：Worker 已部署并**端到端验收全部通过**，访问地址就是最初要求的
> `https://xlm321.dpdns.org/craftlang/`。根域 A 记录已补齐（`xlm321.dpdns.org` → `192.0.2.1`，
> proxied=true，record id `c8f59f8599b33251a68da80cbf90e99d`），路由已切回根域。
> 根域原有的 MX/TXT 邮件记录均保留未动。根路径 `/` 因占位 IP 无源站返回 522，属正常且未被误代理。

## 前置条件

- Node 22 / npm 10 / wrangler 4.165（`npx --no-install wrangler`）。
- 项目根目录 `E:\local_program\CraftLang\tmp\introduce\.env` 含以下四行：
  - `CLOUDFLARE_API_TOKEN=...`
  - `CLOUDFLARE_ACCOUNT_ID=...`
  - `CLOUDFLARE_ZONE_ID=...`（`xlm321.dpdns.org` 所在 Zone）
  - `CF_ZONE_NAME=dpdns.org`（Zone 名称，仅用于查询）
- Token 权限：`Workers Scripts:Edit`、`Workers Routes:Edit`、`Zone:Read`、`DNS:Edit`（DNS 记录已补齐，后续不再需要 DNS:Edit）。
- `xlm321.dpdns.org` 已在 Cloudflare 托管，根域 A 记录 `proxied: true`。

> **安全**：`.env` 绝不能提交到 Git、不能上传 Pages、不能贴进聊天或截图。本文档所有命令只按变量名引用，不回显密钥。

## 文件

- `src/index.js`：反代 Worker，含尾斜杠 301、路径映射、请求/响应头处理、Location 重写、无缓存。
- `wrangler.toml`：Worker 名、入口、路由 `xlm321.dpdns.org/craftlang*`。`zone_id` 已填入实际值；下方命令里的 `__ZONE_ID__` 替换是安全的空操作。

## 1. 部署

在 **PowerShell** 中整段执行（加载 `.env` → 替换占位符 → 部署，不打印密钥）：

```powershell
$envFile = 'E:\local_program\CraftLang\tmp\introduce\.env'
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
# wrangler.toml 中的 zone_id 已填好；换 Zone 时手动改该文件即可。
# 不要用 Set-Content 回写 UTF-8 文件：Windows PowerShell 5.1 默认按 ANSI 写入会破坏非 ASCII 内容。

Set-Location 'E:\local_program\CraftLang\tmp\introduce\worker'
npx --no-install wrangler deploy
```

`wrangler deploy` 会同时上传脚本并注册 `[[routes]]` 路由。

### 兜底：TOML 路由没生效时，用 API 建路由

先临时注释掉 `wrangler.toml` 里的 `[[routes]]` 两段并重新 deploy（只上传脚本），再执行：

```powershell
$json = '{"pattern":"xlm321.dpdns.org/craftlang*","script":"craftlang-path-proxy"}'
curl.exe -sS -X POST "https://api.cloudflare.com/client/v4/zones/$env:CLOUDFLARE_ZONE_ID/workers/routes" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN" `
  -H "Content-Type: application/json" --data-raw $json
```

不要把同一 pattern 重复创建两次。

## 2. DNS 校验（已确认已代理，可只跑第二条）

```powershell
curl.exe -sS "https://api.cloudflare.com/client/v4/zones?name=$env:CF_ZONE_NAME" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN"
curl.exe -sS "https://api.cloudflare.com/client/v4/zones/$env:CLOUDFLARE_ZONE_ID/dns_records?name=xlm321.dpdns.org" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN"
```

只有**完全没有**记录时才补占位 A 记录（`192.0.2.1` 是保留地址，流量由 CF 代理层处理），绝不覆盖已有记录：

```powershell
$body = '{"type":"A","name":"xlm321.dpdns.org","content":"192.0.2.1","proxied":true,"ttl":1}'
curl.exe -sS -X POST "https://api.cloudflare.com/client/v4/zones/$env:CLOUDFLARE_ZONE_ID/dns_records" `
  -H "Authorization: Bearer $env:CLOUDFLARE_API_TOKEN" `
  -H "Content-Type: application/json" --data-raw $body
```

## 3. 前端路径兼容

`index.html` 完全自包含（CSS/JS 全内联，无外部资源、无 `/xxx` 绝对根路径），无需改写。日后变更可用以下命令检查（零输出即安全）：

```powershell
Select-String -Path 'E:\local_program\CraftLang\tmp\introduce\index.html' `
  -Pattern '(src|href)\s*=\s*["''](https?:)?//', '(src|href)\s*=\s*["'']/', 'url\(["'']?/'
```

## 4. 验收

> 当前生效域名是目标域名 `xlm321.dpdns.org`。下面命令已用该域名，全部实测通过。

```powershell
# 1) 无尾斜杠 -> 301 Location: /craftlang/ ；带 query 要保留
curl.exe -I "https://xlm321.dpdns.org/craftlang"
curl.exe -I "https://xlm321.dpdns.org/craftlang?a=1"

# 2) 正常页面 -> 200 + X-Craftlang-Proxy + Cache-Control: no-store
curl.exe -I "https://xlm321.dpdns.org/craftlang/"

# 3) 内容与上游一致
curl.exe -sS "https://xlm321.dpdns.org/craftlang/" | Select-String '<title>'
curl.exe -sS "https://craftlang-tmp.pages.dev/"     | Select-String '<title>'

# 4) 前缀外路径 -> 404
curl.exe -I "https://xlm321.dpdns.org/craftlang2"

# 5) 根路径不应被代理（占位 IP 无源站返回 522，但不应有 X-Craftlang-Proxy）
curl.exe -I "https://xlm321.dpdns.org/"

# 6) 实时日志
Set-Location 'E:\local_program\CraftLang\tmp\introduce\worker'
npx --no-install wrangler tail craftlang-path-proxy
```

**实测结果（2026-11-20，根域）**：① 301 `Location: /craftlang/` ✓ ② 301 `Location: /craftlang/?a=1` ✓ ③ 200 且 title 与上游一致（`<title>CraftLang — C → Minecraft 数据包 编译器深度解析`）✓ ④ 404 ✓ ⑤ 根路径 522 且无标记头 ✓。Version ID `7570efb8-9edf-4876-89b2-ff6dc7aa86dd`。

## 5. 排障表

| 现象 | 可能原因 | 处理 |
|---|---|---|
| deploy 认证失败 | `.env` 未加载 / Token 过期 / 键名不符 | 重跑第 1 步加载；确认四个键名；绝不打印 Token |
| zone not found / 路由创建失败 | `zone_id` 错误；TOML 与 API 重复建路由 | 用第 2 节命令查正确 Zone；二选一建路由 |
| `/craftlang/` 返回 404 | DNS 未 proxied / 路由未生效 / 脚本未部署 | 检查 `proxied:true`；查 `workers/routes` 列表 |
| `/craftlang` 不跳转 | Worker 未部署 / 其他更具体路由抢占 | `wrangler tail`；确认只有一条 `/craftlang*` 路由 |
| 重定向循环 | Location 重写失效 / pattern 写成 `craftlang/*` | 确认 Worker 的 `redirect:'manual'` 与 `rewriteLocation`；pattern 用 `craftlang*` |
| 样式/脚本失效 | 页面引入了外部或绝对资源 | 跑第 3 节 Select-String 检查 |
| 502 / 530 | 上游不可达 | 直接 curl `https://craftlang-tmp.pages.dev/` 验证 |
| 乱码 / 长度错误 | 压缩头与解压后 body 不一致 | 确认 Worker 删除了 `content-encoding`、`content-length` |

## 6. 安全提醒

- 不要执行 `wrangler pages deploy`，避免把项目根目录的 `.env` 上传成静态文件。
- 不要将 Token 写入源码、前端、截图、聊天记录或 Git。
- `.gitignore` 已忽略 `.env`；部署脚本只读取变量值注入进程环境，不落屏。
