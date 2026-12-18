# claude-smg host CLI for Windows PowerShell.
# 功能与 ./gw 保持一致：读取 .env、选择空闲端口（写入 .gw-ports）、
# 通过 docker compose 管理 dev-netgw，并同步 sbx proxy.sandbox；其余命令转发给容器内 netgw。
# Usage: .\gw.ps1 <command> [args]
param(
    [Parameter(Position = 0)]
    [string]$Command,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Stop'
$Dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$EnvFile = Join-Path $Dir '.env'
$ComposeFile = Join-Path $Dir 'compose.yml'
$StateFile = Join-Path $Dir '.gw-ports'
$script:ProxyPort = $null
$script:UiPort = $null

if ([string]::IsNullOrWhiteSpace($Command)) {
    Write-Host @"
Usage: .\gw.ps1 <command> [args]

  up | down | restart | build | logs | sbx
  status | groups | nodes [group] | node <name|index> [group]
  mode [rule|global] | url | test [url] | delay [group]
  update | reload | raw <METHOD> <path> [json]
"@
    exit 0
}

if (-not (Test-Path -LiteralPath $EnvFile)) {
    Write-Error "missing $EnvFile; run: Copy-Item .env.example .env and fill SUB_URL / GW_SECRET"
    exit 1
}

if ($null -eq $Rest) { $Rest = @() }

# 读取配置：进程环境变量优先，其次 .env 文件中的最后一条 KEY=...。
function Get-EnvValue([string]$Key) {
    $v = [Environment]::GetEnvironmentVariable($Key, 'Process')
    if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
    if (Test-Path -LiteralPath $EnvFile) {
        $pattern = '^\s*' + [regex]::Escape($Key) + '='
        $line = Get-Content -LiteralPath $EnvFile | Where-Object { $_ -match $pattern } | Select-Object -Last 1
        if ($line) {
            $val = ($line -split '=', 2)[1]
            return $val.Trim().Trim('"').Trim("'")
        }
    }
    return ''
}

# 读取 .gw-ports 中上次保存的端口。
function Get-StateValue([string]$Key) {
    if (-not (Test-Path -LiteralPath $StateFile)) { return '' }
    $pattern = '^' + [regex]::Escape($Key) + '='
    $line = Get-Content -LiteralPath $StateFile | Where-Object { $_ -match $pattern } | Select-Object -Last 1
    if (-not $line) { return '' }
    return (($line -split '=', 2)[1]).Trim()
}

# 尝试绑定 127.0.0.1:Port，判断端口是否空闲。
function Test-PortFree([int]$Port) {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
    try {
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        $listener.Stop()
    }
}

# 查询 dev-netgw 容器端口映射到宿主机的端口。
function Get-ContainerHostPort([string]$Internal) {
    $baseArgs = @()
    if ($env:DOCKER_CONTEXT) { $baseArgs += @('-c', $env:DOCKER_CONTEXT) }
    $out = & docker @baseArgs port dev-netgw $Internal 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $out) { return '' }
    $m = [regex]::Match(($out | Select-Object -First 1), ':(\d+)\s*$')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

# 端口可复用条件：本容器已发布该端口，或宿主机端口空闲。
function Test-PortUsable([int]$Port, [string]$Internal) {
    $own = Get-ContainerHostPort $Internal
    if ($own -eq "$Port") { return $true }
    return (Test-PortFree $Port)
}

# 端口选择优先级：显式配置 > 已保存值 > 从默认值起向上扫描 200 个端口。
# Avoid 用于避免代理端口和 UI 端口互相冲突。
function Pick-Port([string]$Label, [string]$Internal, [int]$Default, [string]$Explicit, [string]$Saved, [int]$Avoid) {
    if ($Explicit) {
        if ($Explicit -notmatch '^\d+$') {
            Write-Error "invalid ${Label}: $Explicit"
            exit 1
        }
        $p = [int]$Explicit
        if ($Avoid -gt 0 -and $p -eq $Avoid) {
            Write-Error "$Label conflicts with GW_PROXY_PORT ($Avoid)"
            exit 1
        }
        if (Test-PortUsable $p $Internal) { return $p }
        Write-Error "$Label port $p is already in use; change it or unset it to auto-select"
        exit 1
    }
    if ($Saved -and $Saved -match '^\d+$') {
        $p = [int]$Saved
        if (($Avoid -le 0 -or $p -ne $Avoid) -and (Test-PortUsable $p $Internal)) { return $p }
    }
    $p = $Default
    for ($i = 0; $i -lt 200; $i++) {
        if (($Avoid -le 0 -or $p -ne $Avoid) -and (Test-PortUsable $p $Internal)) { return $p }
        $p++
    }
    Write-Error "no free port found for $Label starting at $Default"
    exit 1
}

# 解析并持久化代理端口（容器 7890）和 UI/API 端口（容器 9090）。
function Resolve-Ports {
    $expProxy = Get-EnvValue 'GW_PROXY_PORT'
    $expUi = Get-EnvValue 'GW_UI_PORT'
    $savedProxy = Get-StateValue 'GW_PROXY_PORT'
    $savedUi = Get-StateValue 'GW_UI_PORT'
    $script:ProxyPort = Pick-Port 'GW_PROXY_PORT' '7890/tcp' 17890 $expProxy $savedProxy 0
    $script:UiPort = Pick-Port 'GW_UI_PORT' '9090/tcp' 19090 $expUi $savedUi $script:ProxyPort
    Set-Content -LiteralPath $StateFile -Value @(
        "GW_PROXY_PORT=$($script:ProxyPort)",
        "GW_UI_PORT=$($script:UiPort)"
    ) -Encoding ascii
}

# 把 sbx 全局沙箱出站代理指向本网关；GW_SBX_SKIP=1（环境变量或 .env）可跳过。
# 新沙箱立即生效；已存在沙箱需要重启 sbx daemon。
function Configure-Sbx {
    if ((Get-EnvValue 'GW_SBX_SKIP') -eq '1') { return }
    if (-not (Get-Command sbx -ErrorAction SilentlyContinue)) { return }
    $want = "http://127.0.0.1:$($script:ProxyPort)"
    $cur = (& sbx settings get proxy.sandbox 2>$null | Out-String).Trim()
    if ($cur -eq $want) {
        Write-Host "netgw: sbx proxy.sandbox already $want"
        return
    }
    & sbx settings set proxy.sandbox $want *> $null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "netgw: sbx proxy.sandbox -> $want (new sandboxes use immediately; run 'sbx daemon restart' for existing sandboxes)"
    } else {
        Write-Warning "failed to update sbx proxy.sandbox; run manually: sbx settings set proxy.sandbox $want"
    }
}

# 调用 docker，并透传 DOCKER_CONTEXT 指定的上下文。
function Invoke-Docker {
    param([string[]]$DockerArgs)
    $baseArgs = @()
    if ($env:DOCKER_CONTEXT) { $baseArgs += @('-c', $env:DOCKER_CONTEXT) }
    & docker @baseArgs @DockerArgs
    return $LASTEXITCODE
}

$ComposeArgs = @('compose', '--env-file', $EnvFile, '-f', $ComposeFile)

# 子命令分发：up/sbx 处理端口与 sbx 配置，其余交给 compose 或容器内 netgw。
switch ($Command) {
    'up' {
        Resolve-Ports
        $env:GW_PROXY_PORT = "$($script:ProxyPort)"
        $env:GW_UI_PORT = "$($script:UiPort)"
        $code = Invoke-Docker -DockerArgs ($ComposeArgs + @('up', '-d', '--build') + $Rest)
        if ($code -eq 0) {
            Configure-Sbx
            Write-Host "netgw: proxy http://127.0.0.1:$($script:ProxyPort)  ui http://127.0.0.1:$($script:UiPort)/ui/"
        }
        exit $code
    }
    'sbx' {
        Resolve-Ports
        Configure-Sbx
        exit 0
    }
    'down'    { exit (Invoke-Docker -DockerArgs ($ComposeArgs + @('down') + $Rest)) }
    'restart' { exit (Invoke-Docker -DockerArgs ($ComposeArgs + @('restart') + $Rest)) }
    'build'   { exit (Invoke-Docker -DockerArgs ($ComposeArgs + @('build') + $Rest)) }
    'logs'    { exit (Invoke-Docker -DockerArgs (@('logs', '-f', '--tail=100', 'dev-netgw') + $Rest)) }
    default   { exit (Invoke-Docker -DockerArgs (@('exec', '-i', 'dev-netgw', 'netgw', $Command) + $Rest)) }
}
