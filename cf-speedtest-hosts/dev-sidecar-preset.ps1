<#
.SYNOPSIS
  Write the best IP from result.csv into dev-sidecar's native "IP preset" config.

.DESCRIPTION
  This is the conflict-free way on a machine running docmirror/dev-sidecar:
  dev-sidecar takes over the system proxy, so plain hosts entries are bypassed.
  Its own server.preSetIpList acts like hosts INSIDE the proxy and is applied
  before the request leaves the machine.

  Only the target hostname entries inside server.preSetIpList are added/removed.
  All other config (GitHub IPs, DNS settings, plugins, etc.) is preserved.
  A timestamped backup of config.json is created before every write.

  Default action is Preview: no file is changed until -Action Apply is used.
  Quit dev-sidecar (tray icon -> Exit) before Apply, then start it again.

.EXAMPLE
  .\dev-sidecar-preset.ps1
  .\dev-sidecar-preset.ps1 -Action Apply
  .\dev-sidecar-preset.ps1 -Action Apply -Hosts dash.cloudflare.com
  .\dev-sidecar-preset.ps1 -Action Status
  .\dev-sidecar-preset.ps1 -Action Disable
#>
param(
    [string]$ConfigPath = (Join-Path $env:USERPROFILE '.dev-sidecar\config.json'),
    [string]$CsvPath = (Join-Path $PSScriptRoot 'result.csv'),
    [ValidateSet('Preview', 'Apply', 'Disable', 'Status')]
    [string]$Action = 'Preview',
    [ValidateSet('Balanced', 'Speed', 'Latency', 'Multi')]
    [string]$Strategy = 'Balanced',
    [string[]]$Hosts = @('dash.cloudflare.com', 'opencode.xlm321.dpdns.org'),
    [int]$Count = 3,
    [string[]]$IpOverride
)

$ErrorActionPreference = 'Stop'
$toolDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$backupDir = Join-Path $toolDir 'backups'

function Import-Candidates {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "CSV not found: $Path" }
    $raw = [System.IO.File]::ReadAllLines($Path)
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $list = New-Object System.Collections.Generic.List[object]
    for ($i = 1; $i -lt $raw.Count; $i++) {
        $p = $raw[$i].Trim() -split ','
        if ($p.Count -lt 7) { continue }
        $ip = $p[0].Trim()
        if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { continue }
        try {
            $loss = [double]::Parse($p[3], $ci)
            $lat = [double]::Parse($p[4], $ci)
            $spd = [double]::Parse($p[5], $ci)
        } catch { continue }
        if ($loss -gt 0 -or $spd -le 0) { continue }
        $list.Add([pscustomobject]@{
            IP = $ip; Loss = $loss; Latency = $lat; Speed = $spd; Region = $p[6].Trim()
        })
    }
    return $list.ToArray()
}

function Select-Candidates {
    param($Items, [string]$Mode, [int]$Wanted, [string[]]$Override)
    if ($Override -and $Override.Count -gt 0) { return @($Override) }
    $maxSpeed = ($Items | Measure-Object -Property Speed -Maximum).Maximum
    $threshold = $maxSpeed * 0.9
    $fast = @($Items | Where-Object { $_.Speed -ge $threshold } | Sort-Object Latency)
    switch ($Mode) {
        'Speed' { return @((@($Items | Sort-Object Speed -Descending | Select-Object -First 1))[0].IP) }
        'Latency' { return @((@($Items | Sort-Object Latency | Select-Object -First 1))[0].IP) }
        'Balanced' {
            if ($fast.Count -gt 0) { return @($fast[0].IP) }
            return @((@($Items | Sort-Object Latency | Select-Object -First 1))[0].IP)
        }
        'Multi' {
            $ordered = @()
            $ordered += $fast
            $ordered += @($Items | Where-Object { $_.Speed -lt $threshold } | Sort-Object Latency)
            $seen = @{}
            $out = @()
            foreach ($it in $ordered) {
                if (-not $seen.ContainsKey($it.IP)) { $out += $it.IP; $seen[$it.IP] = $true }
                if ($out.Count -ge $Wanted) { break }
            }
            return $out
        }
    }
}

function Get-Config {
    if (-not (Test-Path -LiteralPath $ConfigPath)) { throw "config.json not found: $ConfigPath" }
    $text = [System.IO.File]::ReadAllText($ConfigPath, [Text.Encoding]::UTF8)
    return ($text | ConvertFrom-Json)
}

function Set-Config {
    param($Config)
    if (-not (Test-Path -LiteralPath $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $backupDir ('dev-sidecar-config.bak.' + $stamp)
    Copy-Item -LiteralPath $ConfigPath -Destination $backup -Force
    $json = $Config | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($ConfigPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host ('Backup: ' + $backup)
}

function Get-PresetObject {
    param($Config)
    if (-not $Config.PSObject.Properties['server']) {
        $Config | Add-Member -NotePropertyName server -NotePropertyValue ([pscustomobject]@{})
    }
    if (-not $Config.server.PSObject.Properties['preSetIpList']) {
        $Config.server | Add-Member -NotePropertyName preSetIpList -NotePropertyValue ([pscustomobject]@{})
    }
    return $Config.server.preSetIpList
}

function Test-DevSidecarRunning {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -match 'dev.?sidecar|DevSidecar'
    })
    return $procs.Count -gt 0
}

$cfg = Get-Config
$preset = Get-PresetObject -Config $cfg

switch ($Action) {
    'Status' {
        Write-Host ('Config: ' + $ConfigPath)
        foreach ($h in $Hosts) {
            if ($preset.PSObject.Properties[$h]) {
                $ips = @($preset.$h.PSObject.Properties | Where-Object { $_.Value -eq $true } | ForEach-Object { $_.Name })
                Write-Host ($h + ' -> ' + ($ips -join ', '))
            } else {
                Write-Host ($h + ' -> (not set)')
            }
        }
    }

    'Preview' {
        $candidates = Import-Candidates -Path $CsvPath
        if ($candidates.Count -eq 0) { throw 'No usable IP in result.csv.' }
        $ips = @(Select-Candidates -Items $candidates -Mode $Strategy -Wanted $Count -Override $IpOverride)
        Write-Host ('Strategy: ' + $Strategy + ' -> ' + ($ips -join ', '))
        Write-Host '=== would write into server.preSetIpList ==='
        $idx = 0
        foreach ($h in $Hosts) {
            $ip = $ips[$idx % $ips.Count]
            Write-Host ('  "' + $h + '": { "' + $ip + '": true }')
            $idx++
        }
        Write-Host 'Nothing written. Use -Action Apply to commit.'
    }

    'Apply' {
        if (Test-DevSidecarRunning) {
            throw 'dev-sidecar is running. Quit it from the tray icon first, then run Apply again.'
        }
        $candidates = Import-Candidates -Path $CsvPath
        if ($candidates.Count -eq 0) { throw 'No usable IP in result.csv.' }
        $ips = @(Select-Candidates -Items $candidates -Mode $Strategy -Wanted $Count -Override $IpOverride)
        $idx = 0
        foreach ($h in $Hosts) {
            $ip = $ips[$idx % $ips.Count]
            $entry = [pscustomobject]@{}
            $entry | Add-Member -NotePropertyName $ip -NotePropertyValue $true
            if ($preset.PSObject.Properties[$h]) {
                $preset.PSObject.Properties.Remove($h)
            }
            $preset | Add-Member -NotePropertyName $h -NotePropertyValue $entry
            $idx++
        }
        Set-Config -Config $cfg
        Write-Host ('Updated ' + $idx + ' hostname(s) with ' + ($ips -join ', '))
        Write-Host 'Start dev-sidecar again, then open https://dash.cloudflare.com/'
    }

    'Disable' {
        if (Test-DevSidecarRunning) {
            throw 'dev-sidecar is running. Quit it from the tray icon first, then run Disable again.'
        }
        $changed = 0
        foreach ($h in $Hosts) {
            if ($preset.PSObject.Properties[$h]) {
                $preset.PSObject.Properties.Remove($h)
                $changed++
            }
        }
        if ($changed -eq 0) { Write-Host 'Nothing to disable.'; return }
        Set-Config -Config $cfg
        Write-Host ('Removed ' + $changed + ' hostname(s). Other dev-sidecar settings untouched.')
    }
}
