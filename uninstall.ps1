# claude-smg 一键卸载脚本（Windows PowerShell）。
# 默认清理 dev-netgw 容器/compose 网络、dev-netgw:local 镜像、.gw-ports，
# 并在 proxy.sandbox 指向本网关时取消该设置；不修改宿主代理客户端。
# .env 与 local-config\ 仅在 -Purge 时删除；-DryRun 只打印计划。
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

# 打印用法和默认清理范围。
function Usage {
    @"
claude-smg uninstall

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

# 解析 PowerShell 参数（兼容 --xxx 和 -Xxx 写法）。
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

# 探测依赖是否可用，后续清理按可用性跳过缺失组件。
$DockerAvailable = $null -ne (Get-Command docker -ErrorAction SilentlyContinue)
$SbxAvailable = $null -ne (Get-Command sbx -ErrorAction SilentlyContinue)

# 与 gw.ps1 / POSIX uninstall 一致：DOCKER_CONTEXT 存在时所有 docker 命令携带 -c。
$DockerBase = @()
if ($env:DOCKER_CONTEXT) { $DockerBase += @('-c', $env:DOCKER_CONTEXT) }

# 解析网关代理端口：.gw-ports > docker port > 默认 17890。
$ProxyPort = ''
if (Test-Path -LiteralPath $StateFile) {
    $line = Get-Content -LiteralPath $StateFile | Where-Object { $_ -match '^GW_PROXY_PORT=(\d+)' } | Select-Object -Last 1
    if ($line -match '^GW_PROXY_PORT=(\d+)') { $ProxyPort = $Matches[1] }
}
if (-not $ProxyPort -and $DockerAvailable) {
    $portLine = (& docker @DockerBase port dev-netgw 7890/tcp 2>$null | Select-Object -First 1)
    if ($portLine -and $portLine -match ':(\d+)\s*$') { $ProxyPort = $Matches[1] }
}
if (-not $ProxyPort) { $ProxyPort = '17890' }

# -DryRun 只输出将要执行的动作，不实际删除或修改。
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

# 未指定 -Yes 时需要交互确认；重定向输入时直接失败。
if (-not $Yes) {
    if ([Console]::IsInputRedirected) { Fail 'confirmation required; pass -Yes' }
    $answer = Read-Host 'Remove dev-netgw container/image and restore sbx proxy setting? [y/N]'
    if ($answer -notmatch '^(?i)y(es)?$') { Write-Output 'Aborted.'; exit 0 }
}

# 清理 Docker 资源：优先 compose down 删除网络，再兜底删除容器和镜像。
if ($DockerAvailable) {
    if (Test-Path -LiteralPath $ComposeFile) {
        if (Test-Path -LiteralPath $EnvFile) {
            & docker @DockerBase compose --env-file $EnvFile -f $ComposeFile down --remove-orphans 2>$null | Out-Null
        } else {
            $env:SUB_URL = 'dummy'
            $env:GW_SECRET = 'dummy'
            & docker @DockerBase compose -f $ComposeFile down --remove-orphans 2>$null | Out-Null
        }
    }
    & docker @DockerBase rm -f dev-netgw 2>$null | Out-Null
    if (-not $KeepImage) {
        & docker @DockerBase image rm dev-netgw:local 2>$null | Out-Null
    }
} else {
    Write-Warning 'docker not found; skipping container/image cleanup'
}

# 恢复 sbx 设置：指定 -SbxProxy 则设为该值，否则仅在当前值指向本网关时取消。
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

# 清理状态文件；敏感配置仅在 -Purge 时删除。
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
