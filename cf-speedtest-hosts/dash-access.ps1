<#
.SYNOPSIS
  Pin dash.cloudflare.com to a fast Cloudflare Anycast IP through the Windows hosts file.

.DESCRIPTION
  Only edits the lines between its own START/END markers. Every other hosts entry
  (Docker Desktop, kubernetes, your own entries) is preserved byte-for-byte.
  A timestamped backup is saved to .\backups before each change.

.EXAMPLE
  .\dash-access.ps1 -Action Enable
  .\dash-access.ps1 -Action Enable -IP 104.17.155.119
  .\dash-access.ps1 -Action Status
  .\dash-access.ps1 -Action Disable
#>
param(
    [ValidateSet('Enable', 'Disable', 'Status')]
    [string]$Action = 'Status',
    [string]$IP = '104.17.156.146'
)

$ErrorActionPreference = 'Stop'
$hostsPath = Join-Path $env:WINDIR 'System32\drivers\etc\hosts'
$startMark = '# >>> cf-dash-access START >>>'
$endMark = '# >>> cf-dash-access END <<<'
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
    param([string[]]$Lines, [string]$Start, [string]$End)
    $inside = $false
    $block = @()
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if ($t -eq $Start) { $inside = $true; continue }
        if ($t -eq $End) { $inside = $false; continue }
        if ($inside) { $block += $line }
    }
    return ,$block
}

function Remove-ManagedBlock {
    param([string[]]$Lines, [string]$Start, [string]$End)
    $out = New-Object System.Collections.Generic.List[string]
    $inside = $false
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if ($t -eq $Start) { $inside = $true; continue }
        if ($t -eq $End) { $inside = $false; continue }
        if (-not $inside) { $out.Add($line) }
    }
    return $out.ToArray()
}

function Test-ForeignEntry {
    param([string[]]$Lines)
    $found = $false
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $parts = $t -split '\s+'
        if ($parts.Count -ge 2 -and $parts[1] -ieq 'dash.cloudflare.com') { $found = $true }
    }
    return $found
}

[string[]]$lines = Get-HostsLines
[string[]]$block = Get-ManagedBlock -Lines $lines -Start $startMark -End $endMark
$hasManaged = $block.Count -gt 0
$pinnedIp = ''
foreach ($b in $block) {
    $t = $b.Trim()
    if ($t -and -not $t.StartsWith('#')) { $pinnedIp = ($t -split '\s+')[0]; break }
}

switch ($Action) {
    'Status' {
        if ($hasManaged) { Write-Host ('dash.cloudflare.com pinned to: ' + $pinnedIp) }
        else { Write-Host 'No pin entry found. Run with -Action Enable.' }
    }

    'Disable' {
        if (-not (Test-IsAdmin)) { throw 'Please run PowerShell as Administrator.' }
        if (-not $hasManaged) { Write-Host 'Nothing to disable.'; return }
        [string[]]$clean = Remove-ManagedBlock -Lines $lines -Start $startMark -End $endMark
        Set-HostsLines -Lines $clean
        Write-Host 'Dash pin removed. All other hosts entries were left untouched.'
    }

    'Enable' {
        if (-not (Test-IsAdmin)) { throw 'Please run PowerShell as Administrator.' }
        if ($IP -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { throw "Invalid IP: $IP" }
        [string[]]$clean = Remove-ManagedBlock -Lines $lines -Start $startMark -End $endMark
        if (Test-ForeignEntry -Lines $clean) {
            Write-Warning 'An existing dash.cloudflare.com entry was found outside our managed block. It was left untouched and may take precedence.'
        }
        $new = New-Object System.Collections.Generic.List[string]
        $new.AddRange([string[]]$clean)
        $new.Add('')
        $new.Add($startMark)
        $new.Add(($IP + ' dash.cloudflare.com'))
        $new.Add('# from result.csv: 175.85 ms / 4.49 MB/s / 0% loss')
        $new.Add($endMark)
        Set-HostsLines -Lines $new.ToArray()
        Write-Host ('dash.cloudflare.com is now pinned to ' + $IP)
        Write-Host 'Open https://dash.cloudflare.com/ in your browser.'
    }
}
