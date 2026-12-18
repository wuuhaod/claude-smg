# sbx-netgw host CLI for Windows PowerShell.
# Usage: .\gw.ps1 <command> [args]   (same commands as ./gw)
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

if ([string]::IsNullOrWhiteSpace($Command)) {
    Write-Host @"
Usage: .\gw.ps1 <command> [args]

  up | down | restart | build | logs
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

function Invoke-Docker {
    param([string[]]$DockerArgs)
    $dc = $env:DOCKER_CONTEXT
    if ($dc) {
        & docker -c $dc @DockerArgs
    } else {
        & docker @DockerArgs
    }
    exit $LASTEXITCODE
}

$ComposeArgs = @('compose', '--env-file', $EnvFile, '-f', $ComposeFile)

switch ($Command) {
    'up'      { Invoke-Docker -DockerArgs ($ComposeArgs + @('up', '-d', '--build') + $Rest) }
    'down'    { Invoke-Docker -DockerArgs ($ComposeArgs + @('down') + $Rest) }
    'restart' { Invoke-Docker -DockerArgs ($ComposeArgs + @('restart') + $Rest) }
    'build'   { Invoke-Docker -DockerArgs ($ComposeArgs + @('build') + $Rest) }
    'logs'    { Invoke-Docker -DockerArgs (@('logs', '-f', '--tail=100', 'dev-netgw') + $Rest) }
    default   { Invoke-Docker -DockerArgs (@('exec', '-i', 'dev-netgw', 'netgw', $Command) + $Rest) }
}
