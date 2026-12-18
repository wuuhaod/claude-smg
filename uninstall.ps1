# One-click uninstaller for sbx-mihomo-gateway (Windows PowerShell).
$ErrorActionPreference = 'Stop'

$Dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$StateFile = Join-Path $Dir '.gw-ports'
$EnvFile = Join-Path $Dir '.env'
$ComposeFile = Join-Path $Dir 'compose.yml'

$Yes = $false
$Purge = $false
$KeepImage = $false
$DryRun = $false
$SbxProxy = ''

function Usage {
    @"
sbx-mihomo-gateway uninstall

Usage:
  .\uninstall.ps1 [options]

Options:
  -Yes, --yes            skip confirmation
  -Purge, --purge        also remove .env and local-config\
  -KeepImage, --keep-image keep Docker image dev-netgw:local
  -SbxProxy URL, --sbx-proxy URL  restore sbx proxy.sandbox to URL
  -DryRun, --dry-run     print actions without changing anything
  -h, --help             show this help

Default actions:
  - stop/remove dev-netgw container and its compose project/network
  - remove Docker image dev-netgw:local (unless -KeepImage)
  - remove .gw-ports
  - unset sbx proxy.sandbox if it points to this gateway's host port
  - .env and local-config\ are kept unless -Purge is passed

It does not edit host proxy clients (FlClash / Clash Verge Rev / Clash Party).
Disable/remove the override script mihomo-override.js there manually.
"@
}

function Fail([string]$Message) {
    Write-Error "uninstall: $Message"
    exit 1
}

$i = 0
while ($i -lt $args.Count) {
    $a = [string]$args[$i]
    switch -Exact ($a.ToLowerInvariant()) {
        '--yes' { $Yes = $true }
        '-yes' { $Yes = $true }
        '-y' { $Yes = $true }
        '--purge' { $Purge = $true }
        '-purge' { $Purge = $true }
        '--keep-image' { $KeepImage = $true }
        '-keepimage' { $KeepImage = $true }
        '--dry-run' { $DryRun = $true }
        '-dryrun' { $DryRun = $true }
        '--sbx-proxy' {
            $i++
            if ($i -ge $args.Count) { Fail '--sbx-proxy requires a value' }
            $SbxProxy = [string]$args[$i]
        }
        '-sbxproxy' {
            $i++
            if ($i -ge $args.Count) { Fail '-SbxProxy requires a value' }
            $SbxProxy = [string]$args[$i]
        }
        '-h' { Usage; exit 0 }
        '--help' { Usage; exit 0 }
        default { Fail "unknown option: $a (try --help)" }
    }
    $i++
}

$DockerAvailable = $null -ne (Get-Command docker -ErrorAction SilentlyContinue)
$SbxAvailable = $null -ne (Get-Command sbx -ErrorAction SilentlyContinue)

$ProxyPort = ''
if (Test-Path -LiteralPath $StateFile) {
    $line = Get-Content -LiteralPath $StateFile | Where-Object { $_ -match '^GW_PROXY_PORT=(\d+)' } | Select-Object -Last 1
    if ($line -match '^GW_PROXY_PORT=(\d+)') { $ProxyPort = $Matches[1] }
}
if (-not $ProxyPort -and $DockerAvailable) {
    $portLine = (& docker port dev-netgw 7890/tcp 2>$null | Select-Object -First 1)
    if ($portLine -and $portLine -match ':(\d+)\s*$') { $ProxyPort = $Matches[1] }
}
if (-not $ProxyPort) { $ProxyPort = '17890' }

if ($DryRun) {
    Write-Output '[dry-run] would remove compose stack/container dev-netgw and its network'
    if (-not $KeepImage) { Write-Output '[dry-run] would remove image dev-netgw:local' }
    Write-Output "[dry-run] would remove $StateFile"
    if ($Purge) { Write-Output "[dry-run] would remove $EnvFile and $(Join-Path $Dir 'local-config')" }
    if ($SbxProxy) {
        Write-Output "[dry-run] would set sbx proxy.sandbox to $SbxProxy"
    } else {
        Write-Output "[dry-run] would unset sbx proxy.sandbox if it equals http://127.0.0.1:$ProxyPort"
    }
    exit 0
}

if (-not $Yes) {
    if ([Console]::IsInputRedirected) { Fail 'confirmation required; pass -Yes' }
    $answer = Read-Host 'Remove dev-netgw container/image and restore sbx proxy setting? [y/N]'
    if ($answer -notmatch '^(?i)y(es)?$') { Write-Output 'Aborted.'; exit 0 }
}

if ($DockerAvailable) {
    if (Test-Path -LiteralPath $ComposeFile) {
        if (Test-Path -LiteralPath $EnvFile) {
            & docker compose --env-file $EnvFile -f $ComposeFile down --remove-orphans 2>$null | Out-Null
        } else {
            $env:SUB_URL = 'dummy'
            $env:GW_SECRET = 'dummy'
            & docker compose -f $ComposeFile down --remove-orphans 2>$null | Out-Null
        }
    }
    & docker rm -f dev-netgw 2>$null | Out-Null
    if (-not $KeepImage) {
        & docker image rm dev-netgw:local 2>$null | Out-Null
    }
} else {
    Write-Warning 'docker not found; skipping container/image cleanup'
}

if ($SbxAvailable) {
    $cur = (& sbx settings get proxy.sandbox 2>$null | Out-String).Trim()
    if ($SbxProxy) {
        & sbx settings set proxy.sandbox $SbxProxy 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Output "sbx: proxy.sandbox -> $SbxProxy"
            Write-Output 'sbx: run "sbx daemon restart" for existing sandboxes'
        } else {
            Write-Warning "failed to set sbx proxy.sandbox; run manually: sbx settings set proxy.sandbox $SbxProxy"
        }
    } elseif ($cur -and $cur -eq "http://127.0.0.1:$ProxyPort") {
        & sbx settings unset proxy.sandbox 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Output "sbx: proxy.sandbox unset (was $cur)"
            Write-Output 'sbx: run "sbx daemon restart" for existing sandboxes'
        } else {
            Write-Warning 'failed to unset sbx proxy.sandbox; run manually: sbx settings unset proxy.sandbox'
        }
    } else {
        if (-not $cur) { $cur = 'unset' }
        Write-Output "sbx: proxy.sandbox left unchanged ($cur)"
    }
}

if (Test-Path -LiteralPath $StateFile) { Remove-Item -LiteralPath $StateFile -Force }
if ($Purge) {
    if (Test-Path -LiteralPath $EnvFile) { Remove-Item -LiteralPath $EnvFile -Force }
    $localDir = Join-Path $Dir 'local-config'
    if (Test-Path -LiteralPath $localDir) { Remove-Item -LiteralPath $localDir -Recurse -Force }
}

Write-Output ''
Write-Output 'Uninstalled dev-netgw.'
Write-Output 'Manual step: in FlClash / Clash Verge Rev / Clash Party, disable or remove the override script (host/mihomo-override.js).'
if (-not $Purge) {
    Write-Output 'Kept .env and local-config\; remove them manually or rerun with -Purge.'
}
