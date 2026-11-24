<#
.SYNOPSIS
  Pick the best Cloudflare Anycast IP(s) from result.csv and pin host(s) via hosts file.

.DESCRIPTION
  Conflict-safe design:
    - only lines between cf-speedtest-hosts START/END markers are ever modified
    - Docker Desktop / kubernetes / your own hosts entries are preserved untouched
    - if another entry for a target hostname exists outside our block, that hostname
      is SKIPPED with a warning (no duplicate, no override)
    - every write creates a timestamped backup in .\backups
    - -Action Disable removes ONLY our block, so other tools keep working

  Default action is Preview: nothing is written until you pass -Action Apply.

.EXAMPLE
  .\update-hosts.ps1
  .\update-hosts.ps1 -Action Apply -Strategy Balanced
  .\update-hosts.ps1 -Action Apply -Strategy Speed -Hosts dash.cloudflare.com
  .\update-hosts.ps1 -Action Apply -Strategy Multi -Count 3
  .\update-hosts.ps1 -Action Status
  .\update-hosts.ps1 -Action Disable
#>
param(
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
$hostsPath = Join-Path $env:WINDIR 'System32\drivers\etc\hosts'
$startMark = '# >>> cf-speedtest-hosts START >>>'
$endMark = '# >>> cf-speedtest-hosts END <<<'
$toolDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$backupDir = Join-Path $toolDir 'backups'

function Test-IsAdmin {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-HostsLines {
    if (-not (Test-Path -LiteralPath $hostsPath)) { throw "hosts file not found: $hostsPath" }
    return [System.IO.File]::ReadAllLines($hostsPath)
}

function Set-HostsLines {
    param([string[]]$Lines)
    if (-not (Test-IsAdmin)) { throw 'Write requires PowerShell as Administrator.' }
    if (-not (Test-Path -LiteralPath $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $backupDir ('hosts.bak.' + $stamp)
    Copy-Item -LiteralPath $hostsPath -Destination $backup -Force
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllLines($hostsPath, $Lines, $enc)
    Write-Host ('Backup: ' + $backup)
    & ipconfig /flushdns | Out-Null
    Write-Host 'DNS cache flushed.'
}

function Get-ManagedBlock {
    param([string[]]$Lines)
    $inside = $false
    $block = @()
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if ($t -eq $startMark) { $inside = $true; continue }
        if ($t -eq $endMark) { $inside = $false; continue }
        if ($inside) { $block += $line }
    }
    return ,$block
}

function Remove-ManagedBlock {
    param([string[]]$Lines)
    $out = New-Object System.Collections.Generic.List[string]
    $inside = $false
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if ($t -eq $startMark) { $inside = $true; continue }
        if ($t -eq $endMark) { $inside = $false; continue }
        if (-not $inside) { $out.Add($line) }
    }
    return $out.ToArray()
}

function Test-ForeignEntry {
    param([string[]]$Lines, [string]$HostName)
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $parts = $t -split '\s+'
        if ($parts.Count -ge 2 -and $parts[1] -ieq $HostName) { return $true }
    }
    return $false
}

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
        'Speed' {
            return @((@($Items | Sort-Object Speed -Descending | Select-Object -First 1))[0].IP)
        }
        'Latency' {
            return @((@($Items | Sort-Object Latency | Select-Object -First 1))[0].IP)
        }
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
                if (-not $seen.ContainsKey($it.IP)) {
                    $out += $it.IP
                    $seen[$it.IP] = $true
                }
                if ($out.Count -ge $Wanted) { break }
            }
            return $out
        }
    }
}

[string[]]$lines = Get-HostsLines
[string[]]$block = Get-ManagedBlock -Lines $lines
$candidates = Import-Candidates -Path $CsvPath
if (($Action -eq 'Apply' -or $Action -eq 'Preview') -and ($candidates.Count -eq 0)) {
    throw 'No usable IP in result.csv (need 0% packet loss and download speed > 0).'
}
$ips = @()
if ($Action -eq 'Apply' -or $Action -eq 'Preview') {
    $ips = @(Select-Candidates -Items $candidates -Mode $Strategy -Wanted $Count -Override $IpOverride)
}

switch ($Action) {
    'Status' {
        if ($block.Count -gt 0) {
            Write-Host '=== current cf-speedtest-hosts block ==='
            $block | ForEach-Object { Write-Host $_ }
        } else {
            Write-Host 'No cf-speedtest-hosts block found.'
        }
    }

    'Disable' {
        if ($block.Count -eq 0) { Write-Host 'Nothing to disable.'; return }
        [string[]]$clean = Remove-ManagedBlock -Lines $lines
        Set-HostsLines -Lines $clean
        Write-Host 'Our block removed. All other hosts entries were left untouched.'
    }

    'Preview' {
        Write-Host '=== candidates from result.csv ==='
        $candidates | Select-Object -First 10 | Format-Table -AutoSize IP, Latency, Speed, Region
        Write-Host ('Strategy: ' + $Strategy + ' -> ' + ($ips -join ', '))
        [string[]]$clean = Remove-ManagedBlock -Lines $lines
        $skipped = @()
        foreach ($h in $Hosts) {
            if (Test-ForeignEntry -Lines $clean -HostName $h) { $skipped += $h }
        }
        if ($skipped.Count -gt 0) {
            Write-Warning ('Skipped (entry exists outside our block): ' + ($skipped -join ', '))
        }
        Write-Host '=== lines that would be added ==='
        Write-Host $startMark
        $idx = 0
        foreach ($h in $Hosts) {
            if ($skipped -contains $h) { continue }
            $ip = $ips[$idx % $ips.Count]
            Write-Host ($ip + ' ' + $h)
            $idx++
        }
        Write-Host $endMark
        Write-Host 'Nothing written. Use -Action Apply to commit.'
    }

    'Apply' {
        [string[]]$clean = Remove-ManagedBlock -Lines $lines
        $skipped = @()
        foreach ($h in $Hosts) {
            if (Test-ForeignEntry -Lines $clean -HostName $h) { $skipped += $h }
        }
        if ($skipped.Count -gt 0) {
            Write-Warning ('Skipped (entry exists outside our block): ' + ($skipped -join ', '))
        }
        $new = New-Object System.Collections.Generic.List[string]
        $new.AddRange([string[]]$clean)
        $new.Add('')
        $new.Add($startMark)
        $new.Add('# generated by update-hosts.ps1 from result.csv')
        $idx = 0
        foreach ($h in $Hosts) {
            if ($skipped -contains $h) { continue }
            $ip = $ips[$idx % $ips.Count]
            $new.Add(($ip + ' ' + $h))
            $idx++
        }
        $new.Add($endMark)
        if ($idx -eq 0) {
            Write-Host 'No hostname was updated (all were skipped). Nothing written.'
            return
        }
        Set-HostsLines -Lines $new.ToArray()
        Write-Host ('Updated ' + $idx + ' host(s) with: ' + ($ips -join ', '))
    }
}
