# Cloudflare IP 加速（基于 result.csv）

## 关键前提：本机装有 dev-sidecar

`docmirror/dev-sidecar` 启动后会接管**系统代理**。代理开启时，浏览器把域名交给本地代理解析，
Windows hosts 文件里的映射会被绕过。所以在本机：

- **推荐**：用 dev-sidecar 自带的「IP 预设置」（`server.preSetIpList`），它相当于代理内部的 hosts，零冲突。
- **备选**：只有当 dev-sidecar 关闭时，改 hosts 才生效。

三个脚本都不会动 dev-sidecar 的 GitHub IP、DNS、插件等其他设置；每次写配置前都会备份到 `.\backups`。

## 一、推荐方案：写入 dev-sidecar IP 预设置

选出的 IP：`104.17.156.146`（175.85 ms / 4.49 MB/s / 0% 丢包，SJC 节点）。

```powershell
Set-Location 'E:\local_program\CraftLang\tmp\introduce\cf-speedtest-hosts'

# 1. 先看会写什么（不改动任何文件）
.\dev-sidecar-preset.ps1

# 2. 右键托盘图标退出 dev-sidecar（必须先退出，否则脚本会拒绝写入）

# 3. 写入配置
.\dev-sidecar-preset.ps1 -Action Apply

# 4. 重新启动 dev-sidecar，然后浏览器打开
#    https://dash.cloudflare.com/
```

默认写入两个域名：`dash.cloudflare.com` 和 `opencode.xlm321.dpdns.org`。
只写 Dashboard：

```powershell
.\dev-sidecar-preset.ps1 -Action Apply -Hosts dash.cloudflare.com
```

换其他选 IP 策略：

```powershell
.\dev-sidecar-preset.ps1 -Action Apply -Strategy Speed     # 最快 104.17.155.119
.\dev-sidecar-preset.ps1 -Action Apply -Strategy Multi -Count 3
```

撤销（同样要先退出 dev-sidecar）：

```powershell
.\dev-sidecar-preset.ps1 -Action Disable
.\dev-sidecar-preset.ps1 -Action Status
```

配置文件：`C:\Users\BNBM\.dev-sidecar\config.json`（只改 `server.preSetIpList`）。

## 二、备选方案：hosts（dev-sidecar 关闭时有效）

```powershell
# Dashboard 一键锁定（需管理员权限运行 PowerShell）
.\dash-access.ps1 -Action Enable
.\dash-access.ps1 -Action Enable -IP 104.17.155.119
.\dash-access.ps1 -Action Disable
.\dash-access.ps1 -Action Status

# 通用工具：默认 Preview 不写入
.\update-hosts.ps1
.\update-hosts.ps1 -Action Apply
.\update-hosts.ps1 -Action Disable
```

两个 hosts 脚本只修改自己标记块内的行，遇到其他工具（Docker Desktop、dev-sidecar 或你自己）
写的同名条目会跳过并警告，不会覆盖。改 hosts 后自动执行 `ipconfig /flushdns`。

## 三、验证

```powershell
# dev-sidecar 方案：在 dev-sidecar 运行时
curl.exe -I "https://dash.cloudflare.com/"

# 浏览器直接打开，应能正常进入 Cloudflare Dashboard 登录页
# https://dash.cloudflare.com/
```

## 四、注意

- Cloudflare Anycast IP 会变动，失效时重跑 CloudflareSpeedTest 并重新 Apply。
- 这些 IP 是共享的，不专属于你的域名，写 hosts / IP 预设置只是锁定接入节点。
- 备份在 `.\backups\`，可直接把备份文件覆盖回 `config.json` 或 hosts 文件恢复。
