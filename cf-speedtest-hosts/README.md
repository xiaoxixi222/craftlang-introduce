# Cloudflare Anycast IP 选速与固定

## 关键前提：本机装有 dev-sidecar

- **推荐**：用 dev-sidecar 自带的「IP 预设置」（`server.preSetIpList`），它相当于代理内部的 hosts，零冲突。
- **备选**：直接改 Windows hosts 文件；dev-sidecar 运行时会接管系统代理，hosts 条目会被绕过。

所有工具只从同目录的 `result.csv`（CloudflareSpeedTest 输出）挑选候选 IP；该文件里的 IP 是共享的 Cloudflare 接入节点，不是私有资产，失效时重跑测速更新即可。

## 一、推荐方案：写入 dev-sidecar IP 预设置

默认写入两个域名：`dash.cloudflare.com` 和一个占位自定义域名 `your-host.example`。按需用 `-Hosts` 换成自己的域名。

```powershell
# 从仓库根目录执行
Set-Location 'cf-speedtest-hosts'
.\dev-sidecar-preset.ps1                 # 默认 Preview：只看不写
.\dev-sidecar-preset.ps1 -Action Apply -Hosts dash.cloudflare.com, your-host.example
.\dev-sidecar-preset.ps1 -Action Status
.\dev-sidecar-preset.ps1 -Action Disable
```

`-Action Apply`/`Disable` 会写入配置，执行前先从托盘退出 dev-sidecar，写完再启动。配置文件位置：`%USERPROFILE%\.dev-sidecar\config.json`（只改 `server.preSetIpList`，其他设置不动）。

## 二、备选方案：hosts 文件

```powershell
Set-Location 'cf-speedtest-hosts'

# 通用工具：默认 Preview 不写入
.\update-hosts.ps1
.\update-hosts.ps1 -Action Apply -Strategy Balanced
.\update-hosts.ps1 -Action Apply -Strategy Speed -Hosts dash.cloudflare.com
.\update-hosts.ps1 -Action Apply -Strategy Multi -Count 3
.\update-hosts.ps1 -Action Status
.\update-hosts.ps1 -Action Disable

# Dashboard 一键锁定（需管理员权限运行 PowerShell；IP 默认取自脚本参数）
.\dash-access.ps1 -Action Enable
.\dash-access.ps1 -Action Status
.\dash-access.ps1 -Action Disable
```

两个 hosts 脚本只修改自己标记块内的行，遇到其他工具（Docker Desktop、dev-sidecar 或你自己）写的同名条目会跳过并警告，不会覆盖。改 hosts 后自动执行 `ipconfig /flushdns`。

`dash-access.ps1` 的可选参数：`-Action Enable|Disable|Status`、`-IP <Anycast IP>`（默认值为脚本内的示例 IP，按最新 `result.csv` 覆盖）。

## 三、验证

```powershell
# dev-sidecar 方案：在 dev-sidecar 运行时
curl.exe -I "https://dash.cloudflare.com/"
```

浏览器直接打开 `https://dash.cloudflare.com/`，应能正常进入 Cloudflare Dashboard 登录页。

## 四、注意

- Cloudflare Anycast IP 会变动，失效时重跑 CloudflareSpeedTest 更新 `result.csv` 并重新 Apply。
- 这些 IP 是共享的，不专属于你的域名，写 hosts / IP 预设置只是锁定接入节点。
- 备份在 `.\backups\`（已被 `.gitignore` 忽略），可直接把备份文件覆盖回 `config.json` 或 hosts 文件恢复。
- 公开仓库中不要写入本机用户名、绝对路径或私有域名；脚本默认值和本文示例均为占位符。
