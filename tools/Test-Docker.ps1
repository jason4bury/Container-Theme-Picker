<#
.SYNOPSIS
    Tests Container Theme Picker against real Docker and a real Jellyfin, using only throwaway test
    containers that this script makes and removes again.

.DESCRIPTION
    Makes a temporary folder in %TEMP% with a small compose file (project ctp-test-<number>): two tiny
    containers (node:24-alpine, sleeping) with TP_THEME lines, and a Jellyfin on 127.0.0.1:18196 with no
    media and no volumes. It finishes Jellyfin's first-run setup with a made-up test user, then checks:
    docker compose ls finds the project, docker ps says running, Apply changes the .env, recreating puts the
    new theme in the container, Undo puts it back, and Jellyfin's custom CSS is set, kept and put back.
    At the end the project is taken down (docker compose down) and the folder removed.
    The engine runs in test mode: it refuses any other project and any Jellyfin not on 127.0.0.1.
    Needs the node:24-alpine and jellyfin/jellyfin images. Prints PASS/FAIL lines; exit code 1 on any failure.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-Docker.ps1

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param([int]$JellyfinPort = 18196)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$text = [IO.File]::ReadAllText((Join-Path $root 'src\Container-Theme-Picker.ps1'))
$m = [regex]::Match($text, '(?s)#region ENGINE\r?\n(.*?)#endregion ENGINE')
$work = Join-Path $env:TEMP "ctp-docker-test-$PID"
New-Item -ItemType Directory -Path $work -Force | Out-Null
$script:TestMode = $true; $script:DemoMode = $false; $script:AppVersion = 'test'
$script:DataDir = Join-Path $work 'data'; $script:HistoryDir = Join-Path $script:DataDir 'history'; $script:CacheDir = Join-Path $script:DataDir 'cache'; $script:LogPath = Join-Path $script:DataDir 'test.log'
foreach ($d in $script:DataDir, $script:HistoryDir, $script:CacheDir) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
. ([scriptblock]::Create($m.Groups[1].Value))

$script:Fails = 0; $script:Passes = 0
function Assert-That([string]$Name, [bool]$Ok, [string]$Got = '') {
    if ($Ok) { $script:Passes++; Write-Output "PASS  $Name" } else { $script:Fails++; Write-Output "FAIL  $Name $(if ($Got) { "(got: $Got)" })" }
}
function Get-ContainerTheme([string]$Project, [string]$Service) {
    $r = Invoke-Docker @('ps', '-q', '--filter', "label=com.docker.compose.project=$Project", '--filter', "label=com.docker.compose.service=$Service")
    $id = $r.Out.Trim()
    if (-not $id) { return '' }
    $e = Invoke-Docker @('inspect', '--format', '{{range .Config.Env}}{{println .}}{{end}}', $id)
    foreach ($l in ($e.Out -split "`r?`n")) { if ($l -match '^TP_THEME=(.*)$') { return $Matches[1] } }
    return ''
}

$project = "ctp-test-$PID"
$compose = Join-Path $work 'docker-compose.yml'
$envPath = Join-Path $work '.env'
[IO.File]::WriteAllText($compose, @"
services:
  radarr-test:
    image: node:24-alpine
    command: ["sleep", "600"]
    environment:
      - TP_HOTIO=true
      - TP_THEME=`${THEME}
  lidarr-test:
    image: node:24-alpine
    command: ["sleep", "600"]
    environment:
      - DOCKER_MODS=ghcr.io/themepark-dev/theme.park:lidarr
      - TP_THEME=`${THEME}
  jellyfin-test:
    image: jellyfin/jellyfin:latest
    ports:
      - "127.0.0.1:${JellyfinPort}:8096"
"@.Replace("`r`n", "`n"))
[IO.File]::WriteAllText($envPath, "# test stack`nTHEME=nord`n")

try {
    $up = Invoke-Docker @('compose', '-p', $project, '-f', $compose, 'up', '-d') 180
    Assert-That 'test stack started' ($up.Code -eq 0) $up.Err
    Assert-That 'docker compose ls finds the project' ((Get-ComposeProject $compose) -eq $project) (Get-ComposeProject $compose)
    $st = Get-ContainerStates $project
    Assert-That 'docker ps: running' ($st['radarr-test'] -eq 'running' -and $st['lidarr-test'] -eq 'running') (($st.Keys | ForEach-Object { "$_=$($st[$_])" }) -join ' ')
    Assert-That 'container has nord now' ((Get-ContainerTheme $project 'radarr-test') -eq 'nord')

    # Apply dracula and recreate, as the app does.
    $plan = New-ChangePlan 'docker test'
    $cmp = Read-ComposeFile $compose; $plan.Docs[$compose] = $cmp.Doc
    $vars = Get-EnvValues (Read-TextFile $envPath)
    $ts = @(Get-ThemedServices $cmp $vars $work)
    Assert-That 'two themed services found' ($ts.Count -eq 2) $ts.Count
    Add-ThemeChanges -Plan $plan -Compose $cmp -Vars $vars -Services $ts -Theme 'dracula' -Community $false -EnvPath $envPath
    [void](Invoke-ChangePlan $plan)
    Assert-SafeProject $project
    $a = Get-RecreateArguments $project $compose $envPath @($plan.Recreate)
    $r = Invoke-Docker $a 180
    Assert-That 'recreate ran' ($r.Code -eq 0) $r.Err
    Assert-That 'recreated containers have dracula' ((Get-ContainerTheme $project 'radarr-test') -eq 'dracula' -and (Get-ContainerTheme $project 'lidarr-test') -eq 'dracula') "$(Get-ContainerTheme $project 'radarr-test')"
    Assert-That 'jellyfin-test was not recreated (--no-deps, not listed)' ($r.Err -notmatch 'jellyfin-test')
    [void](Undo-Change (Get-LastChange))
    $r = Invoke-Docker (Get-RecreateArguments $project $compose $envPath @('radarr-test')) 180
    Assert-That 'undo + recreate: nord again' ((Get-ContainerTheme $project 'radarr-test') -eq 'nord')
    $refused = $false; try { Assert-SafeProject 'media' } catch { $refused = $true }
    Assert-That 'test mode refuses any other project' $refused

    # Jellyfin: first-run setup with a made-up user, then a token.
    $base = "http://127.0.0.1:$JellyfinPort"
    $ready = $false
    for ($i = 0; $i -lt 60 -and -not $ready; $i++) { try { $ready = ((Invoke-AppWebRequest "$base/System/Info/Public") -match 'Version') } catch { Start-Sleep -Seconds 2 } }
    Assert-That 'test Jellyfin answers' $ready
    $hdr = @{ Authorization = 'MediaBrowser Client="ctp-test", Device="test", DeviceId="ctp-test", Version="1.0"' }
    [void](Invoke-AppWebRequest -Url "$base/Startup/Configuration" -Method POST -Body '{"UICulture":"en-GB","MetadataCountryCode":"GB","PreferredMetadataLanguage":"en"}' -Headers $hdr)
    [void](Invoke-AppWebRequest -Url "$base/Startup/User" -Headers $hdr)
    [void](Invoke-AppWebRequest -Url "$base/Startup/User" -Method POST -Body '{"Name":"ctptest","Password":"ctp-test-only"}' -Headers $hdr)
    [void](Invoke-AppWebRequest -Url "$base/Startup/Complete" -Method POST -Body '{}' -Headers $hdr)
    $auth = Invoke-AppWebRequest -Url "$base/Users/AuthenticateByName" -Method POST -Body '{"Username":"ctptest","Pw":"ctp-test-only"}' -Headers $hdr | ConvertFrom-Json
    $key = [string]$auth.AccessToken
    Assert-That 'test Jellyfin token' ([bool]$key)
    Set-JellyfinCss $base $key ".mine { color: red; }"
    $old = [string](Get-JellyfinBranding $base $key).CustomCss
    $plan = New-ChangePlan 'jellyfin'
    $plan.Theme = 'nord'
    $plan.Jellyfin = [pscustomobject]@{ Url = $base; Block = (Get-JellyfinThemeCss 'nord' $false); Old = $old; New = (Set-CssBlock $old (Get-JellyfinThemeCss 'nord' $false)) }
    $set = { param($css) Set-JellyfinCss $base $key $css }
    [void](Invoke-ChangePlan $plan -SetCss $set)
    $now = [string](Get-JellyfinBranding $base $key).CustomCss
    Assert-That 'Jellyfin: theme.park block set, own CSS kept' ((Get-CssTheme $now).Theme -eq 'nord' -and $now.Contains('.mine { color: red; }')) $now
    [void](Undo-Change (Get-LastChange) -SetCss $set)
    Assert-That 'Jellyfin: undo puts the old CSS back' (([string](Get-JellyfinBranding $base $key).CustomCss) -eq $old)
    $refused = $false; try { [void](Get-JellyfinBranding 'http://192.168.1.10:8096' 'x') } catch { $refused = $_.Exception.Message -like 'Test mode*' }
    Assert-That 'test mode refuses a Jellyfin not on 127.0.0.1' $refused
} catch {
    $script:Fails++
    Write-Output "FAIL  stopped: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
} finally {
    $down = Invoke-Docker @('compose', '-p', $project, '-f', $compose, 'down', '-v', '--remove-orphans') 120
    Write-Output "Test stack taken down (exit code $($down.Code))."
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
"$script:Passes passed, $script:Fails failed"
if ($script:Fails) { exit 1 }
