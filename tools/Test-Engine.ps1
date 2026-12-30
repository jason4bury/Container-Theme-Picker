<#
.SYNOPSIS
    Engine tests for Container Theme Picker: reading compose files and .env files, working out and making
    theme changes, backups and Undo, the master-folder rule, Jellyfin's CSS block and theme colours.

.DESCRIPTION
    Loads only the ENGINE region of src\Container-Theme-Picker.ps1 (no window) in test mode, with its
    data folder in %TEMP%. Everything is written in a throwaway folder in %TEMP% that is removed at the
    end; nothing else on the PC is read or written. -Online also fetches theme.park's list and a few
    themes' CSS (read only). Prints PASS/FAIL lines; exit code 1 on any failure.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-Engine.ps1 -Online

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Online, [string]$Script)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $Script) { $Script = Join-Path $root 'src\Container-Theme-Picker.ps1' }
$text = [IO.File]::ReadAllText($Script)
$m = [regex]::Match($text, '(?s)#region ENGINE\r?\n(.*?)#endregion ENGINE')
if (-not $m.Success) { throw "Couldn't find the engine in $Script." }

$work = Join-Path $env:TEMP "ctp-engine-test-$PID"
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
New-Item -ItemType Directory -Path $work | Out-Null
$script:TestMode = $true; $script:DemoMode = $false
$script:AppVersion = 'test'
$script:DataDir = Join-Path $work 'data'
$script:HistoryDir = Join-Path $script:DataDir 'history'
$script:CacheDir = Join-Path $script:DataDir 'cache'
$script:LogPath = Join-Path $script:DataDir 'test.log'
foreach ($d in $script:DataDir, $script:HistoryDir, $script:CacheDir) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
. ([scriptblock]::Create($m.Groups[1].Value))

$script:Fails = 0; $script:Passes = 0
function Assert-That([string]$Name, [bool]$Ok, [string]$Got = '') {
    if ($Ok) { $script:Passes++; Write-Output "PASS  $Name" } else { $script:Fails++; Write-Output "FAIL  $Name $(if ($Got) { "(got: $Got)" })" }
}
function Write-Lf([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, ($Text -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding($false))) }
function Write-Crlf([string]$Path, [string]$Text, [switch]$Bom) { [IO.File]::WriteAllText($Path, (($Text -replace "`r`n", "`n") -replace "`n", "`r`n"), (New-Object Text.UTF8Encoding([bool]$Bom))) }

try {
    # ---------------------------------------------------------------- variables
    $v = @{ THEME = 'nord'; EMPTY = ''; HOTIO = 'C:/themes/hotio' }
    Assert-That 'resolve ${THEME}' ((Resolve-ComposeText '${THEME}' $v) -eq 'nord')
    Assert-That 'resolve ${X:-${THEME}}' ((Resolve-ComposeText '${THEME_RADARR:-${THEME}}' $v) -eq 'nord')
    Assert-That 'resolve ${EMPTY:-d} uses default' ((Resolve-ComposeText '${EMPTY:-d}' $v) -eq 'd')
    Assert-That 'resolve ${EMPTY-d} keeps empty' ((Resolve-ComposeText '${EMPTY-d}' $v) -eq '')
    Assert-That 'resolve $THEME and $$' ((Resolve-ComposeText 'a-$THEME-$$x' $v) -eq 'a-nord-$x')
    Assert-That 'resolve ${UNSET:+alt}' ((Resolve-ComposeText '[${UNSET:+alt}][${THEME:+alt}]' $v) -eq '[][alt]')
    $c = Get-VariableChain '${THEME_RADARR:-${THEME}}'
    Assert-That 'chain of a per-app variable' ($c.Kind -eq 'var' -and ($c.Vars -join ',') -eq 'THEME_RADARR,THEME') ($c.Vars -join ',')
    Assert-That 'chain with a default' ((Get-VariableChain '${THEME:-nord}').Default -eq 'nord')
    Assert-That 'literal chain' ((Get-VariableChain 'dracula').Kind -eq 'literal')
    Assert-That 'complex chain' ((Get-VariableChain 'x${THEME}').Kind -eq 'complex')
    Assert-That 'used variable falls back' ((Get-UsedVariable $c $v) -eq 'THEME')
    Assert-That 'used variable is own when set' ((Get-UsedVariable $c @{ THEME = 'nord'; THEME_RADARR = 'dracula' }) -eq 'THEME_RADARR')

    # ---------------------------------------------------------------- compose variants
    $dir = Join-Path $work 'stack'; New-Item -ItemType Directory -Path $dir | Out-Null
    $composePath = Join-Path $dir 'docker-compose.yml'
    $envPath = Join-Path $dir '.env'
    Write-Crlf $composePath @'
# Test stack (made up)
name: teststack
services:

  radarr:
    image: ghcr.io/hotio/radarr
    container_name: radarr
    environment:
      - PUID=1000
      - TP_HOTIO=true
      - TP_THEME=${THEME}   # the shared theme
    volumes:
      - ${CONFIGS}/radarr:/config
      - ${HOTIO}/98-themepark-radarr:/etc/cont-init.d/98-themepark

  lidarr:
    image: lscr.io/linuxserver/lidarr:latest
    environment:
      PUID: 1000
      DOCKER_MODS: "linuxserver/mods:universal-ffmpeg|ghcr.io/themepark-dev/theme.park:lidarr"
      TP_THEME: ${THEME}

  sonarr:
    image: ghcr.io/hotio/sonarr
    environment:
      - TP_HOTIO=true
      - TP_THEME=${THEME_SONARR:-${THEME}}
      - TP_ADDON=sonarr-4k-logo
    volumes:
      - type: bind
        source: ./themes/98-themepark-sonarr
        target: /etc/cont-init.d/98-themepark

  whisparr:
    image: ghcr.io/hotio/whisparr
    environment:
      - "TP_THEME=plex"
      - TP_HOTIO=true

  emby:
    image: lscr.io/linuxserver/emby
    environment:
      - DOCKER_MODS=ghcr.io/themepark-dev/theme.park:emby

  plain:
    image: nginx
    environment:
      - FOO=bar

networks:
  default:
    name: test
'@ -Bom
    Write-Crlf $envPath @'
# Made-up settings
CONFIGS=C:/configs
HOTIO=C:/themes/hotio

# THEME
THEME=nord   # theme.park theme
THEME_SONARR=dracula
'@
    $cmp = Read-ComposeFile $composePath
    Assert-That 'compose: 6 services read' ($cmp.Services.Count -eq 6) "$($cmp.Services.Count)"
    $vars = Get-EnvValues (Read-TextFile $envPath)
    Assert-That '.env: inline comment dropped' ($vars['THEME'] -eq 'nord') $vars['THEME']
    $ts = @(Get-ThemedServices $cmp $vars $dir)
    Assert-That 'themed: 5 found (plain left out)' ($ts.Count -eq 5) (($ts | ForEach-Object { $_.Name }) -join ',')
    $r = $ts | Where-Object Name -eq 'radarr'; $l = $ts | Where-Object Name -eq 'lidarr'; $s = $ts | Where-Object Name -eq 'sonarr'; $w = $ts | Where-Object Name -eq 'whisparr'; $e = $ts | Where-Object Name -eq 'emby'
    Assert-That 'radarr: hotio, nord, script path' ($r.Kind -eq 'hotio' -and $r.Theme -eq 'nord' -and $r.App -eq 'radarr' -and $r.ScriptPath -eq 'C:/themes/hotio/98-themepark-radarr') "$($r.Kind) $($r.Theme) $($r.ScriptPath)"
    Assert-That 'lidarr: map style, joined mods' ($l.Kind -eq 'mod' -and $l.App -eq 'lidarr' -and $l.Theme -eq 'nord') "$($l.Kind) $($l.App)"
    Assert-That 'sonarr: own variable, long volume, add-on' ($s.Theme -eq 'dracula' -and $s.UsedVar -eq 'THEME_SONARR' -and $s.OwnVar -and ($s.Addons -join '|') -eq 'sonarr-4k-logo' -and $s.ScriptPath -like '*themes*98-themepark-sonarr') "$($s.Theme) $($s.UsedVar) $($s.ScriptPath)"
    Assert-That 'whisparr: quoted literal' ($w.Theme -eq 'plex' -and $w.Chain.Kind -eq 'literal' -and $w.App -eq 'whisparr') "$($w.Theme) $($w.Chain.Kind)"
    Assert-That 'emby: mod with no TP_THEME (organizr)' ($e.Kind -eq 'mod' -and $e.Chain.Kind -eq 'none' -and $e.Theme -eq 'organizr') "$($e.Theme)"

    # ---------------------------------------------------------------- one theme for all
    $plan = New-ChangePlan 'test all'
    $cmp = Read-ComposeFile $composePath; $plan.Docs[$composePath] = $cmp.Doc
    $vars = Get-EnvValues (Read-TextFile $envPath)
    $ts = @(Get-ThemedServices $cmp $vars $dir)
    Add-ThemeChanges -Plan $plan -Compose $cmp -Vars $vars -Services @($ts | Where-Object { $_.Name -in 'radarr', 'lidarr' }) -Theme 'dracula' -Community $false -EnvPath $envPath -AllServices $ts
    Assert-That 'plan: THEME only, no compose edits' ($plan.ComposeEdits -eq 0 -and ($plan.Lines -join '|') -match 'THEME=nord  ->  THEME=dracula') ($plan.Lines -join ' | ')
    Assert-That 'plan: no warning (the others use their own or none)' ($plan.Warnings.Count -eq 0) ($plan.Warnings -join ' ')
    $p0 = New-ChangePlan 'warn'
    $p0.Docs[$composePath] = (Read-ComposeFile $composePath).Doc
    Add-ThemeChanges -Plan $p0 -Compose $cmp -Vars $vars -Services @($ts | Where-Object Name -eq 'radarr') -Theme 'dracula' -Community $false -EnvPath $envPath -AllServices $ts
    Assert-That 'plan: warns lidarr uses THEME too' (($p0.Warnings -join ' ') -match 'lidarr') ($p0.Warnings -join ' ')
    Assert-That 'plan: recreate radarr, lidarr' (($plan.Recreate -join ',') -eq 'radarr,lidarr') ($plan.Recreate -join ',')
    $before = [IO.File]::ReadAllBytes($envPath)
    $hist = Invoke-ChangePlan $plan
    $after = Read-TextFile $envPath
    Assert-That '.env: CRLF kept, comment kept' ($after.Newline -eq "`r`n" -and ($after.Lines -contains 'THEME=dracula   # theme.park theme')) ($after.Lines -join '/')
    Assert-That '.env: nothing else changed' ($after.Lines.Count -eq 7)
    Assert-That 'compose untouched' (-not $plan.Docs[$composePath].Changed)
    Assert-That 'backup made' (Test-Path -LiteralPath (Join-Path $hist 'manifest.json'))
    $last = Get-LastChange
    Assert-That 'last change found' ($last -and (Split-Path -Leaf $last.Dir) -eq (Split-Path -Leaf $hist)) "$($last.Dir) / $hist"
    [void](Undo-Change $last)
    Assert-That 'undo puts .env back byte for byte' ([Convert]::ToBase64String([IO.File]::ReadAllBytes($envPath)) -eq [Convert]::ToBase64String($before))
    Assert-That 'undo marks it undone' (-not (Get-LastChange))

    # ---------------------------------------------------------------- own theme for one app
    $composeBefore = [IO.File]::ReadAllBytes($composePath)
    $plan = New-ChangePlan 'own radarr'
    $cmp = Read-ComposeFile $composePath; $plan.Docs[$composePath] = $cmp.Doc
    $vars = Get-EnvValues (Read-TextFile $envPath); $ts = @(Get-ThemedServices $cmp $vars $dir)
    Add-ThemeChanges -Plan $plan -Compose $cmp -Vars $vars -Services @($ts | Where-Object Name -eq 'radarr') -Theme 'hotpink' -Community $false -EnvPath $envPath -OwnTheme
    [void](Invoke-ChangePlan $plan)
    $cmp2 = Read-ComposeFile $composePath
    $vars2 = Get-EnvValues (Read-TextFile $envPath)
    $r2 = @(Get-ThemedServices $cmp2 $vars2 $dir) | Where-Object Name -eq 'radarr'
    Assert-That 'own theme: compose line changed, comment kept' (($cmp2.Doc.Lines -join "`n") -match [regex]::Escape('      - TP_THEME=${THEME_RADARR:-${THEME}}   # the shared theme'))
    Assert-That 'own theme: THEME_RADARR after THEME' ((Read-TextFile $envPath).Lines[6] -eq 'THEME_RADARR=hotpink') ((Read-TextFile $envPath).Lines -join '/')
    Assert-That 'own theme: radarr now hotpink, others nord' ($r2.Theme -eq 'hotpink' -and ((@(Get-ThemedServices $cmp2 $vars2 $dir) | Where-Object Name -eq 'lidarr').Theme -eq 'nord'))
    Assert-That 'compose: BOM and CRLF kept' ($cmp2.Doc.Bom -and $cmp2.Doc.Newline -eq "`r`n")

    # back to the shared theme
    $plan = New-ChangePlan 'shared again'
    Add-SharedAgainChanges -Plan $plan -Services @($r2) -EnvPath $envPath
    [void](Invoke-ChangePlan $plan)
    $r3 = @(Get-ThemedServices (Read-ComposeFile $composePath) (Get-EnvValues (Read-TextFile $envPath)) $dir) | Where-Object Name -eq 'radarr'
    Assert-That 'shared again: radarr follows THEME' ($r3.Theme -eq 'nord' -and (Find-EnvLine (Read-TextFile $envPath) 'THEME_RADARR') -lt 0)
    # undo twice gets the original compose back
    [void](Undo-Change (Get-LastChange)); [void](Undo-Change (Get-LastChange))
    Assert-That 'two undos: compose as it was' ([Convert]::ToBase64String([IO.File]::ReadAllBytes($composePath)) -eq [Convert]::ToBase64String($composeBefore))

    # ---------------------------------------------------------------- community themes, literals, none
    $plan = New-ChangePlan 'community'
    $cmp = Read-ComposeFile $composePath; $plan.Docs[$composePath] = $cmp.Doc
    $vars = Get-EnvValues (Read-TextFile $envPath); $ts = @(Get-ThemedServices $cmp $vars $dir)
    Add-ThemeChanges -Plan $plan -Compose $cmp -Vars $vars -Services $ts -Theme 'catppuccin-mocha' -Community $true -EnvPath $envPath -AllServices $ts
    [void](Invoke-ChangePlan $plan)
    $cmp3 = Read-ComposeFile $composePath; $vars3 = Get-EnvValues (Read-TextFile $envPath); $ts3 = @(Get-ThemedServices $cmp3 $vars3 $dir)
    $bad = @($ts3 | Where-Object { $_.Theme -ne 'catppuccin-mocha' -or -not $_.Community } | ForEach-Object { "$($_.Name)=$($_.Theme)/$($_.Community)" })
    Assert-That 'community: every app catppuccin-mocha with TP_COMMUNITY_THEME' ($bad.Count -eq 0) ($bad -join ' ')
    Assert-That 'community: THEME_COMMUNITY=true and THEME_SONARR_COMMUNITY=true' ($vars3['THEME_COMMUNITY'] -eq 'true' -and $vars3['THEME_SONARR_COMMUNITY'] -eq 'true') "$($vars3['THEME_COMMUNITY']) $($vars3['THEME_SONARR_COMMUNITY'])"
    Assert-That 'community: map-style line added in map style' (($cmp3.Doc.Lines -join "`n") -match '      TP_COMMUNITY_THEME: \$\{THEME_COMMUNITY:-false\}')
    Assert-That 'emby got a TP_THEME line' ((@($ts3 | Where-Object Name -eq 'emby')[0].Chain.Kind) -eq 'var')
    Assert-That 'compose still has its networks' (($cmp3.Doc.Lines -join "`n") -match 'networks:\r?\n  default:')
    # and back to a normal theme switches community off
    $plan = New-ChangePlan 'normal again'
    $plan.Docs[$composePath] = $cmp3.Doc
    Add-ThemeChanges -Plan $plan -Compose $cmp3 -Vars $vars3 -Services $ts3 -Theme 'nord' -Community $false -EnvPath $envPath
    [void](Invoke-ChangePlan $plan)
    $ts4 = @(Get-ThemedServices (Read-ComposeFile $composePath) (Get-EnvValues (Read-TextFile $envPath)) $dir)
    Assert-That 'normal again: none community' (-not @($ts4 | Where-Object Community).Count -and -not @($ts4 | Where-Object { $_.Theme -ne 'nord' }).Count) (($ts4 | ForEach-Object { "$($_.Name)=$($_.Theme)/$($_.Community)" }) -join ' ')
    [void](Undo-Change (Get-LastChange)); [void](Undo-Change (Get-LastChange))
    Assert-That 'undo: compose back again' ([Convert]::ToBase64String([IO.File]::ReadAllBytes($composePath)) -eq [Convert]::ToBase64String($composeBefore))

    # ---------------------------------------------------------------- add-ons
    $plan = New-ChangePlan 'addons'
    $cmp = Read-ComposeFile $composePath; $plan.Docs[$composePath] = $cmp.Doc
    $vars = Get-EnvValues (Read-TextFile $envPath); $ts = @(Get-ThemedServices $cmp $vars $dir)
    Add-AddonChanges -Plan $plan -Compose $cmp -Vars $vars -Target ($ts | Where-Object Name -eq 'radarr') -Addons @('radarr-4k-logo', 'radarr-darker') -EnvPath $envPath
    Add-AddonChanges -Plan $plan -Compose $cmp -Vars $vars -Target ($ts | Where-Object Name -eq 'sonarr') -Addons @() -EnvPath $envPath
    [void](Invoke-ChangePlan $plan)
    $ts5 = @(Get-ThemedServices (Read-ComposeFile $composePath) (Get-EnvValues (Read-TextFile $envPath)) $dir)
    Assert-That 'add-ons: radarr two, sonarr none' ((($ts5 | Where-Object Name -eq 'radarr').Addons -join '|') -eq 'radarr-4k-logo|radarr-darker' -and -not ($ts5 | Where-Object Name -eq 'sonarr').Addons.Count)
    [void](Undo-Change (Get-LastChange))

    # ---------------------------------------------------------------- master folder
    $master = Join-Path $work 'master'; New-Item -ItemType Directory -Path $master | Out-Null
    Copy-Item -LiteralPath $composePath -Destination (Join-Path $master 'docker-compose.yml')
    Write-Lf (Join-Path $master 'Env_Windows') "PUID=1000`nTHEME=nord`n"
    Write-Lf (Join-Path $master 'Env_Linux') "PUID=1000`nTHEME=aquamarine`n"
    Assert-That 'master folder seen' (Test-MasterFolder $master)
    Assert-That 'stack folder is not master' (-not (Test-MasterFolder $dir))
    $plan = New-ChangePlan 'master'
    $mc = Read-ComposeFile (Join-Path $master 'docker-compose.yml'); $plan.Docs[(Join-Path $master 'docker-compose.yml')] = $mc.Doc
    $mv = @{ THEME = 'nord' }; $mts = @(Get-ThemedServices $mc $mv $master)
    Add-ThemeChanges -Plan $plan -Compose $mc -Vars $mv -Services $mts -Theme 'dracula' -Community $false -EnvPath (Join-Path $master '.env')
    Assert-That 'master: refused (no .env written)' ($plan.Error -eq 'master' -and -not (Test-Path -LiteralPath (Join-Path $master '.env')))
    $plan = New-ChangePlan 'templates'
    $mc = Read-ComposeFile (Join-Path $master 'docker-compose.yml'); $plan.Docs[(Join-Path $master 'docker-compose.yml')] = $mc.Doc
    Add-ThemeChanges -Plan $plan -Compose $mc -Vars $mv -Services @($mts | Where-Object Name -eq 'lidarr') -Theme 'dracula' -Community $false -EnvPath (Join-Path $master '.env') -UseTemplates
    [void](Invoke-ChangePlan $plan)
    Assert-That 'templates: both Env_* set, LF kept' ([IO.File]::ReadAllText((Join-Path $master 'Env_Windows')) -eq "PUID=1000`nTHEME=dracula`n" -and [IO.File]::ReadAllText((Join-Path $master 'Env_Linux')) -eq "PUID=1000`nTHEME=dracula`n")
    Assert-That 'templates: still no .env' (-not (Test-Path -LiteralPath (Join-Path $master '.env')))
    [void](Undo-Change (Get-LastChange))
    Assert-That 'templates: undo' ([IO.File]::ReadAllText((Join-Path $master 'Env_Linux')) -eq "PUID=1000`nTHEME=aquamarine`n")

    # a new .env in an ordinary folder is made, and Undo takes it away again
    $fresh = Join-Path $work 'fresh'; New-Item -ItemType Directory -Path $fresh | Out-Null
    Copy-Item -LiteralPath $composePath -Destination (Join-Path $fresh 'docker-compose.yml')
    $plan = New-ChangePlan 'fresh'
    $fc = Read-ComposeFile (Join-Path $fresh 'docker-compose.yml'); $plan.Docs[(Join-Path $fresh 'docker-compose.yml')] = $fc.Doc
    Add-ThemeChanges -Plan $plan -Compose $fc -Vars @{} -Services @(Get-ThemedServices $fc @{} $fresh | Where-Object Name -eq 'lidarr') -Theme 'nord' -Community $false -EnvPath (Join-Path $fresh '.env')
    [void](Invoke-ChangePlan $plan)
    Assert-That 'fresh .env made' ([IO.File]::ReadAllText((Join-Path $fresh '.env')).Trim() -eq 'THEME=nord')
    [void](Undo-Change (Get-LastChange))
    Assert-That 'undo takes the new .env away' (-not (Test-Path -LiteralPath (Join-Path $fresh '.env')))

    # test mode never writes outside %TEMP%
    $refused = $false
    try { Assert-SafeWrite 'C:\Windows\ctp-should-not-exist.txt' } catch { $refused = $true }
    Assert-That 'test mode refuses writes outside TEMP' $refused

    # ---------------------------------------------------------------- Jellyfin CSS block
    $mine = ".card { border-radius: 2px; }`n/* my own */"
    $b1 = Get-JellyfinThemeCss 'nord' $false
    $css1 = Set-CssBlock $mine $b1
    Assert-That 'css: block first, own CSS kept' ($css1.StartsWith($script:CssStart) -and $css1.Contains($mine))
    $css2 = Set-CssBlock $css1 (Get-JellyfinThemeCss 'catppuccin-mocha' $true)
    Assert-That 'css: block replaced, only one' (([regex]::Matches($css2, [regex]::Escape($script:CssStart))).Count -eq 1 -and $css2 -notmatch 'nord\.css' -and $css2.Contains($mine))
    $t2 = Get-CssTheme $css2
    Assert-That 'css: theme read back' ($t2.Theme -eq 'catppuccin-mocha' -and $t2.Community)
    $hand = "@import url('https://theme-park.dev/css/base/jellyfin/jellyfin-base.css');`n@import url('https://theme-park.dev/css/theme-options/plex.css');`nbody { color: red; }"
    $css3 = Set-CssBlock $hand $b1
    Assert-That 'css: hand-written theme.park lines taken into the block' ($css3 -notmatch 'plex\.css' -and $css3.Contains('body { color: red; }'))
    Assert-That 'css: empty CSS' ((Set-CssBlock '' $b1).Trim() -eq $b1)

    # ---------------------------------------------------------------- colours
    $c1 = ConvertFrom-CssColour '#2E3440'; Assert-That 'colour #hex' ($c1.R -eq 46 -and $c1.G -eq 52 -and $c1.B -eq 64 -and $c1.A -eq 255)
    $c2 = ConvertFrom-CssColour 'rgba(0, 0, 0, 0.45)'; Assert-That 'colour rgba' ($c2.A -eq 115 -and $c2.R -eq 0)
    $c3 = ConvertFrom-CssColour 'hsla(211, 18%, 45%, 1)'; Assert-That 'colour hsla' ($c3.R -in 93, 94 -and $c3.G -in 114, 115 -and $c3.B -in 135, 136) "$($c3.R),$($c3.G),$($c3.B)"
    $c4 = ConvertFrom-CssColour '121, 184, 202'; Assert-That 'colour r, g, b' ($c4.G -eq 184)
    $c5 = ConvertFrom-CssColour '#ddd'; Assert-That 'colour #rgb' ($c5.R -eq 221)
    $bg = @(ConvertFrom-CssBackground 'url(/resources/blur-noise.png), radial-gradient(ellipse at center bottom, rgba(255, 153, 0, .7) 0%, #3c0015 100%) center center/cover no-repeat fixed')
    Assert-That 'background: picture dropped, radial read' ($bg.Count -eq 1 -and $bg[0].Kind -eq 'radial' -and $bg[0].Y -eq 1 -and $bg[0].Stops.Count -eq 2) "$($bg.Count) $($bg[0].Kind)"
    $bg2 = @(ConvertFrom-CssBackground 'linear-gradient(to right, #000 0%, #fff 100%), #123456')
    Assert-That 'background: two layers, angle' ($bg2.Count -eq 2 -and $bg2[0].Angle -eq 90 -and $bg2[1].Kind -eq 'solid')
    foreach ($pair in @(@('to bottom', 180), @('to top', 0), @('to left', 270), @('to bottom right', 135), @('-90deg', -90))) {
        $lay = @(ConvertFrom-CssBackground "linear-gradient($($pair[0]), #000, #fff)")[0]
        Assert-That "background: '$($pair[0])' is one angle, $($pair[1])" ($lay.Angle -is [double] -and $lay.Angle -eq $pair[1]) "$($lay.Angle)"
    }
    $look = Get-ThemeLook ":root { --main-bg-color: #2E3440; --modal-bg-color: var(--main-bg-color); --button-color: #79b8ca; --accent-color: 121, 184, 202; --text: #D8DEE9; --link-color: var(--text); }"
    Assert-That 'theme look: var() filled in' ($look.Panel[0].Colour.R -eq 46 -and $look.Link.R -eq 216 -and $look.Accent.B -eq 202)

    # ---------------------------------------------------------------- themes.json
    $sample = '{"themes":{"Nord":{"url":"https://theme-park.dev/css/theme-options/nord.css?sha=1"}},"community-themes":{"Catppuccin-mocha":{"url":"https://theme-park.dev/css/community-theme-options/catppuccin-mocha.css?sha=2"}},"addons":{"radarr":{"radarr-4k-logo":"u","radarr-darker":"u"}},"docker-mods":{"radarr":"https://theme-park.dev/docker-mods/radarr/root/etc/cont-init.d/98-themepark"},"applications":{"radarr":{}}}'
    $cat = ConvertFrom-ThemesJson $sample
    Assert-That 'themes.json: two themes, ids, community' ($cat.Themes.Count -eq 2 -and ($cat.Themes | Where-Object Id -eq 'catppuccin-mocha').Community -and ($cat.Themes | Where-Object Id -eq 'nord').Path -eq 'css/theme-options/nord.css')
    Assert-That 'themes.json: add-ons' (($cat.Addons['radarr'] -join ',') -eq 'radarr-4k-logo,radarr-darker')
    Assert-That 'built-in list' ((Get-BuiltInCatalogue).Themes.Count -eq 41)
    Assert-That 'scripts compare ignoring line endings' (Compare-ScriptText ([Text.Encoding]::UTF8.GetBytes("a`r`nb`r`n")) ([Text.Encoding]::UTF8.GetBytes("a`nb")))
    Assert-That 'scripts differ' (-not (Compare-ScriptText ([Text.Encoding]::UTF8.GetBytes("a`nb")) ([Text.Encoding]::UTF8.GetBytes("a`nc"))))
    $ra = Get-RecreateArguments 'ctp-test' $composePath $envPath @('radarr', 'lidarr')
    Assert-That 'recreate arguments' (($ra -join ' ') -eq "compose -p ctp-test -f $composePath --env-file $envPath up -d --no-deps --force-recreate radarr lidarr")

    # ---------------------------------------------------------------- Docker on another machine (v1.01)
    $ra = Get-RecreateArguments 'media' $composePath $envPath @('radarr') 'ssh://admin@192.168.0.10:24'
    Assert-That 'recreate arguments: Docker over SSH' (($ra -join ' ') -eq "-H ssh://admin@192.168.0.10:24 compose -p media -f $composePath --env-file $envPath up -d --no-deps --force-recreate radarr") ($ra -join ' ')
    Assert-That 'docker options: this PC, address, context' ((@(Get-DockerHostArgs '').Count -eq 0) -and ((Get-DockerHostArgs 'ssh://a@b:24') -join ' ') -eq '-H ssh://a@b:24' -and ((Get-DockerHostArgs 'nas') -join ' ') -eq '--context nas')
    Assert-That 'docker label' ((Get-DockerLabel '') -eq "this PC's Docker" -and (Get-DockerLabel 'ssh://admin@192.168.0.10:24') -like '*192.168.0.10 (over SSH)')
    $maps = ConvertFrom-PathMapText '/volume1/homes/me = J:\ ; /volume1 = \\nas\volume1'
    Assert-That 'path map: two pairs, longest first' ($maps.Count -eq 2 -and $maps[0].Remote -eq '/volume1/homes/me')
    Assert-That 'path map: NAS path to drive' ((Convert-HostPath '/volume1/homes/me/themes/hotio/98-themepark-radarr' $maps) -eq 'J:\themes\hotio\98-themepark-radarr') (Convert-HostPath '/volume1/homes/me/themes/hotio/98-themepark-radarr' $maps)
    Assert-That 'path map: other folder to share' ((Convert-HostPath '/volume1/docker/x' $maps) -eq '\\nas\volume1\docker\x')
    Assert-That 'path map: only whole folders' ((Convert-HostPath '/volume10/x' $maps) -eq '/volume10/x' -and (Convert-HostPath '/volume1/homes/meme/x' $maps) -eq '\\nas\volume1\homes\meme\x')
    Assert-That 'path map: no mapping, no change' ((Convert-HostPath '/srv/x' @()) -eq '/srv/x' -and (Convert-HostPath '/98-themepark-x' (ConvertFrom-PathMapText '')) -eq '/98-themepark-x' -and (Convert-HostPath 'C:\x' $maps) -eq 'C:\x')
    Assert-That 'path map: bad lines skipped' ((ConvertFrom-PathMapText "nonsense`nJ:\ = /volume1").Count -eq 0)

    $jm = ConvertFrom-PathMapText '/volume1/homes/me = J:\'
    Assert-That 'PC path to NAS path' ((ConvertTo-HostPath 'J:\docker-compose.yml' $jm) -eq '/volume1/homes/me/docker-compose.yml' -and (ConvertTo-HostPath 'j:\env\a\.env' $jm) -eq '/volume1/homes/me/env/a/.env') (ConvertTo-HostPath 'J:\docker-compose.yml' $jm)
    Assert-That 'PC path to NAS path: not mapped' ((ConvertTo-HostPath 'K:\x.yml' $jm) -eq '' -and (ConvertTo-HostPath 'J:\x' (ConvertFrom-PathMapText '')) -eq '')
    $st = Get-SshTarget 'ssh://admin@192.168.0.10:24'
    Assert-That 'ssh target' ($st.User -eq 'admin' -and $st.Host -eq '192.168.0.10' -and $st.Port -eq '24' -and $null -eq (Get-SshTarget 'nas'))
    Assert-That 'shell word' ((ConvertTo-ShellWord "it's") -eq "'it'\''s'")
    $nasEnv = Join-Path $work 'nas-env.env'; [IO.File]::WriteAllText($nasEnv, "THEME=dark`n")
    $em = ConvertFrom-PathMapText "/volume1/homes/me = $work"
    $rc = Get-RecreateCommand -Project 'media' -ComposePath (Join-Path $work 'docker-compose.yml') -EnvPath $nasEnv -Services @('radarr', 'sonarr') -DockerOn 'ssh://admin@192.168.0.10:24' -Maps $em
    Assert-That 'recreate over SSH runs compose on the NAS' ($rc.Exe -eq 'ssh' -and -not $rc.Error -and $rc.Args[-1] -eq "docker compose -p 'media' -f '/volume1/homes/me/docker-compose.yml' --env-file '/volume1/homes/me/nas-env.env' up -d --no-deps --force-recreate 'radarr' 'sonarr'" -and ($rc.Args[0..5] -join ' ') -eq '-o BatchMode=yes -o ConnectTimeout=15 -p 24') "$($rc.Error) $($rc.Args -join ' | ')"
    $rc = Get-RecreateCommand -Project 'media' -ComposePath 'K:\docker-compose.yml' -EnvPath '' -Services @('radarr') -DockerOn 'ssh://admin@nas:24' -Maps $jm
    Assert-That 'recreate over SSH refused without NAS paths' ($rc.Error -like "Nothing was recreated: Settings > NAS paths*") $rc.Error
    $rc = Get-RecreateCommand -Project 'ctp-test' -ComposePath $composePath -EnvPath $envPath -Services @('radarr') -DockerOn '' -Maps @()
    Assert-That 'recreate on this PC: docker as before' ($rc.Exe -eq 'docker' -and ($rc.Args -join ' ') -eq "compose -p ctp-test -f $composePath --env-file $envPath up -d --no-deps --force-recreate radarr")
    $ls = @([pscustomobject]@{ Name = 'media'; ConfigFiles = '/var/services/homes/me/docker-compose.yml,/volume1/homes/me/docker-compose.yml' })
    $pick = Select-ComposeProject $ls 'J:\docker-compose.yml' 'ssh://me@nas:24'
    Assert-That 'detect: one project listing its file twice (Synology)' ($pick.Name -eq 'media' -and $pick.RemoteFile -eq '/volume1/homes/me/docker-compose.yml' -and -not $pick.Error) "$($pick.Name) $($pick.RemoteFile) $($pick.Error)"
    $ls += [pscustomobject]@{ Name = 'other'; ConfigFiles = '/volume1/other/docker-compose.yml' }
    Assert-That 'detect: two projects, same file name: asks' ((Select-ComposeProject $ls 'J:\docker-compose.yml' 'ssh://me@nas:24').Error -like 'More than one project*')

    $nasDir = Join-Path $work 'nas'
    New-Item -ItemType Directory -Path $nasDir | Out-Null
    $nasCompose = Join-Path $nasDir 'docker-compose.yml'
    [IO.File]::WriteAllText($nasCompose, @'
services:
  lazylibrarian:
    image: lscr.io/linuxserver/lazylibrarian
    environment:
      - DOCKER_MODS=linuxserver/mods:lazylibrarian-ffmpeg
      - DOCKER_MODS=ghcr.io/themepark-dev/theme.park:lazylibrarian
      - TP_THEME=${THEME}
    volumes:
      - ${CONFIGS}/lazylibrarian:/config
  radarr:
    image: ghcr.io/hotio/radarr
    environment:
      - TP_HOTIO=true
      - TP_THEME=${THEME}
    volumes:
      - ${HOTIO}/98-themepark-radarr:/etc/cont-init.d/98-themepark
  whoami:
    image: traefik/whoami
    volumes:
      - ./data:/data
'@)
    $nasVars = @{ THEME = 'dark'; CONFIGS = '/volume1/docker'; HOTIO = '/volume1/homes/me/themes/hotio' }
    $nc = Read-ComposeFile $nasCompose
    $nt = @(Get-ThemedServices $nc $nasVars $nasDir)
    $lz = $nt | Where-Object Name -eq 'lazylibrarian'
    Assert-That 'duplicate key found (DOCKER_MODS twice)' ((@($lz.Duplicates) -join ',') -eq 'DOCKER_MODS') (@($lz.Duplicates) -join ',')
    Assert-That 'duplicate key: the last line counts, so it is a theme.park mod' ($lz.Kind -eq 'mod' -and $lz.App -eq 'lazylibrarian') "$($lz.Kind) $($lz.App)"
    Assert-That 'no duplicates elsewhere' (@(($nt | Where-Object Name -eq 'radarr').Duplicates).Count -eq 0)
    $ho = @(Get-HostOnlyPaths $nc $nasVars @())
    Assert-That 'NAS-only folders found' ($ho.Count -eq 2 -and $ho[0] -eq 'lazylibrarian: /volume1/docker/lazylibrarian') ($ho -join '; ')
    Assert-That 'NAS-only folders: only the given services' (@(Get-HostOnlyPaths $nc $nasVars @('whoami')).Count -eq 0)
    $safe = Test-RecreateSafe -Project 'media' -Services @('radarr') -States @{ radarr = 'running' } -DockerOn '' -HostOnlyPaths $ho
    Assert-That 'recreate refused: NAS folders with Docker on this PC' ($safe.Refuse -like 'Nothing was recreated. Docker on is this PC (blank)*') $safe.Refuse
    $safe = Test-RecreateSafe -Project 'media' -Services @('radarr') -States @{ radarr = 'running' } -DockerOn 'desktop-linux' -HostOnlyPaths $ho
    Assert-That 'recreate refused: NAS folders with the Docker Desktop context' ($safe.Refuse -like 'Nothing was recreated. Docker on is this PC (desktop-linux)*') $safe.Refuse
    $safe = Test-RecreateSafe -Project 'media' -Services @('radarr', 'lidarr') -States @{} -DockerOn 'ssh://a@nas:24' -HostOnlyPaths $ho
    Assert-That 'recreate refused: none of the apps on that Docker' ($safe.Refuse -like '*has no containers in the project "media"*') $safe.Refuse
    $safe = Test-RecreateSafe -Project 'media' -Services @('radarr') -States $null -DockerOn 'ssh://a@nas:24' -HostOnlyPaths $ho
    Assert-That "recreate refused: Docker couldn't be asked" ($safe.Refuse -like "*couldn't be asked*") $safe.Refuse
    $safe = Test-RecreateSafe -Project 'media' -Services @('radarr', 'lidarr') -States @{ radarr = 'running' } -DockerOn 'ssh://a@nas:24' -HostOnlyPaths $ho
    Assert-That 'recreate allowed, one app to be made new' (-not $safe.Refuse -and (@($safe.Missing) -join ',') -eq 'lidarr') "$($safe.Refuse) / $(@($safe.Missing) -join ',')"
    $safe = Test-RecreateSafe -Project 'demo' -Services @('whoami') -States @{ whoami = 'running' } -DockerOn '' -HostOnlyPaths @()
    Assert-That 'recreate allowed on this PC with PC folders' (-not $safe.Refuse)

    if ($Online) {
        $cat = Update-ThemeCatalogue
        Assert-That "online: theme.park list from GitHub ($($cat.Themes.Count) themes)" ($cat.Themes.Count -ge 30 -and $cat.Source -like 'https://raw.githubusercontent.com/*') $cat.Source
        $unread = @()
        foreach ($t in $cat.Themes) {
            $css = Update-ThemeCss $t
            $lk = Get-ThemeLook $css
            if (-not $lk.Page.Count -or -not $lk.Text -or -not $lk.Button) { $unread += $t.Id }
        }
        Assert-That 'online: every theme has a background, text and button colour' ($unread.Count -eq 0) ($unread -join ',')
        # A made-up earlier list without nord: nord shows as new.
        $j = [IO.File]::ReadAllText((Join-Path $script:CacheDir 'themes.json')) -replace '"Nord"\s*:', '"NordGone":' -replace 'theme-options/nord\.css', 'theme-options/nordgone.css'
        [IO.File]::WriteAllText((Join-Path $script:CacheDir 'themes.json'), $j)
        $cat2 = Update-ThemeCatalogue
        Assert-That 'online: new theme flagged' (($cat2.NewIds -join ',') -eq 'nord') ($cat2.NewIds -join ',')
        $sc = Get-LatestHotioScript 'radarr' $cat2
        Assert-That 'online: radarr hotio script fetched' ([Text.Encoding]::UTF8.GetString($sc) -match 'TP_HOTIO')
    }
} catch {
    $script:Fails++
    Write-Output "FAIL  stopped: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
"$script:Passes passed, $script:Fails failed"
if ($script:Fails) { exit 1 }
