<#
.SYNOPSIS
    Container Theme Picker - Pick one theme.park theme for all your Docker apps and Jellyfin, see it first, then apply it in one go.

.DESCRIPTION
    PowerShell/WPF tool for setting the theme.park theme of every themed container in a Docker Compose file, and Jellyfin, in one go.

    Reads your docker compose file and its .env file and lists every service that theme.park themes:
    linuxserver containers with the theme.park Docker mod (DOCKER_MODS ...theme.park:<app>), hotio
    containers with the theme.park script mounted as /etc/cont-init.d/98-themepark (TP_HOTIO=true), and
    anything else with a TP_THEME line. Jellyfin, themed with its custom CSS, gets a row of its own.

    The theme gallery shows every theme.park theme as a card drawn from the theme's own colours (read
    from its CSS on theme.park's GitHub), and a bigger preview shows a made-up app page in the theme you
    pick. Apply sets THEME= (or whichever variable the TP_THEME lines use) in the .env file, Jellyfin's
    custom CSS through its API, and recreates the containers. Every file is backed up first, and
    Undo last change puts it all back.

    The theme list and colours come fresh from theme.park's GitHub repo (themepark-dev/theme.park) each
    start and with Check for new themes; the last good copy is kept, so it works offline too. The hotio
    scripts are compared with the newest ones in the repo, and Update scripts fetches them (asking first).

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Container Theme Picker v<version>\" release folders, their zips and
                                        "Container Theme Picker.lnk", made by Build.cmd (no exe)
    Settings (the Jellyfin API key encrypted for your Windows account), the theme cache and the backups
    that Undo uses (history\): %APPDATA%\Container Theme Picker

    -Demo starts with a made-up compose file and .env in a temporary folder, a pretend Docker and a
    pretend Jellyfin, so you can try everything without touching anything real.

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Demo)

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Container Theme Picker v<version>".
$script:AppName     = 'Container Theme Picker'
$script:AppVersion  = '1.01'
$script:Description = 'PowerShell/WPF tool for setting the theme.park theme of every themed container in a Docker Compose file, and Jellyfin, in one go'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Container-Theme-Picker'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Container-Theme-Picker'   # taskbar ID; the shortcut made by New-ContainerThemePickerShortcut.ps1 uses the same one

# The app's one colour, fixed at build time (no colour setting in the app). Change it here only;
# the light and dark shades are worked out from it. tools\Make-Icon.ps1 reads it to draw the icon.
$script:AccentColour = '#C8643B'   # Terracotta (chosen at build time; no colour setting in the app)
$script:FillColour   = '#A44E2B'   # a deeper terracotta behind white text, so it stays easy to read (5.7:1)

# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if (-not $env:CTP_ENGINE_ONLY -and [Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    if ($Demo) { $argList += '-Demo' }
    Start-Process -FilePath $ps -ArgumentList $argList
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

# Tests set CTP_DATA_DIR: settings in that folder, and test mode (writes only inside %TEMP%, Docker
# only for projects named ctp-test..., Jellyfin only on 127.0.0.1). -Demo uses a temporary folder too.
$script:TestMode = [bool]$env:CTP_DATA_DIR
$script:DemoMode = [bool]$Demo
$script:DataDir = if ($env:CTP_DATA_DIR) { $env:CTP_DATA_DIR }
                  elseif ($script:DemoMode) { Join-Path $env:TEMP 'Container Theme Picker demo' }
                  else { Join-Path $env:APPDATA $script:AppName }
$script:HistoryDir   = Join-Path $script:DataDir 'history'
$script:CacheDir     = Join-Path $script:DataDir 'cache'
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
foreach ($d in $script:DataDir, $script:HistoryDir, $script:CacheDir) { if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

#region ENGINE
# ---------------------------------------------------------------------------
#  The engine: no windows in here. Reading compose and .env files, working out
#  what to change, backups and Undo, theme.park's themes and colours, the hotio
#  scripts, Jellyfin's custom CSS and Docker. tools\Test-Engine.ps1 loads this
#  region on its own, and background jobs get copies of these functions.
# ---------------------------------------------------------------------------
$script:TpRaw      = 'https://raw.githubusercontent.com/themepark-dev/theme.park'
$script:TpSite     = 'https://theme-park.dev'
$script:WebQuickSec = 15   # quick look-ups (house rule)
$script:WebPageSec  = 30   # bigger pages
$script:CssStart   = '/* theme.park - set by Container Theme Picker. Lines between these two comments are replaced when you pick a theme. */'
$script:CssEnd     = '/* theme.park - end */'
$script:HotioTarget = '/etc/cont-init.d/98-themepark'
# Which Docker every docker command talks to: '' (this PC), a docker context name, or a host such as
# ssh://admin@192.168.1.10:22. Set from Settings; background jobs are handed it, so don't overwrite it here.
if (-not (Get-Variable -Name DockerHost -Scope Script -ErrorAction SilentlyContinue)) { $script:DockerHost = '' }
# Host folders that only exist on a NAS or Linux box (Synology, QNAP, Unraid): a compose file using them
# must never be started on this PC's Docker.
$script:HostOnlyPathPattern = '^/(volume\d+|volumeUSB\d+|share|mnt/user|mnt/disk\d+)/'

# Used when theme.park can't be reached and nothing is cached yet (theme.park's list, December 2026).
$script:BuiltInThemes = @(
    'aquamarine', 'dark', 'dracula', 'hotline', 'hotpink', 'maroon', 'nord', 'organizr', 'overseerr', 'plex', 'space-gray'
)
$script:BuiltInCommunity = @(
    'blackberry-abyss', 'blackberry-amethyst', 'blackberry-carol', 'blackberry-dreamscape', 'blackberry-flamingo', 'blackberry-hearth',
    'blackberry-martian', 'blackberry-pumpkin', 'blackberry-royal', 'blackberry-shadow', 'blackberry-solar', 'blackberry-vanta',
    'catppuccin-frappe', 'catppuccin-latte', 'catppuccin-macchiato', 'catppuccin-mocha', 'hotline-old', 'ibracorp', 'mind', 'onedark',
    'pine-shadow', 'power', 'reality', 'rose-pine', 'rose-pine-dawn', 'rose-pine-moon', 'soul', 'space', 'time', 'trueblack'
)

function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-Plural([int]$Count, [string]$One, [string]$Many) { if ($Count -eq 1) { return "1 $One" } return "$Count $Many" }

# --- Web look-ups with a time limit ------------------------------------------
function Test-AppWebTimedOut($Err) {
    <# True when an exception (or one inside it) is a web or network time-out. #>
    for ($e = $Err; $e; $e = $e.InnerException) {
        if ($e -is [TimeoutException]) { return $true }
        if ($e -is [Net.WebException] -and $e.Status -eq [Net.WebExceptionStatus]::Timeout) { return $true }
    }
    return $false
}

function Invoke-AppWebRequest {
    <# A web page or API answer as text, given up after -TimeoutSec seconds in all (15 by default).
       -Method/-Body/-Headers for APIs. Returns the text; throws a plain TimeoutException on a time-out. #>
    param(
        [Parameter(Mandatory)][string]$Url,
        [ValidateRange(1, 600)][int]$TimeoutSec = $script:WebQuickSec,
        [string]$Method = 'GET',
        [string]$Body,
        [hashtable]$Headers,
        [switch]$Bytes
    )
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $rq = [Net.HttpWebRequest][Net.WebRequest]::Create($Url)
        $rq.UserAgent = "ContainerThemePicker/$script:AppVersion"
        $rq.Timeout = $TimeoutSec * 1000
        $rq.ReadWriteTimeout = $TimeoutSec * 1000
        $rq.Method = $Method
        if ($Headers) { foreach ($k in $Headers.Keys) { if ($k -eq 'Accept') { $rq.Accept = $Headers[$k] } else { $rq.Headers[$k] = $Headers[$k] } } }
        if ($PSBoundParameters.ContainsKey('Body')) {
            $data = [Text.Encoding]::UTF8.GetBytes($Body)
            $rq.ContentType = 'application/json'
            $rq.ContentLength = $data.Length
            $st = $rq.GetRequestStream(); try { $st.Write($data, 0, $data.Length) } finally { $st.Dispose() }
        }
        $rs = $rq.GetResponse()
        try {
            $in = $rs.GetResponseStream()
            $ms = New-Object IO.MemoryStream
            try {
                $buf = New-Object byte[] 16384
                while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                    $ms.Write($buf, 0, $n)
                    if ($clock.Elapsed.TotalSeconds -gt $TimeoutSec) { throw (New-Object TimeoutException("$(([Uri]$Url).Host) didn't answer within $TimeoutSec seconds. Check your connection, then try again.")) }
                }
                if ($Bytes) { return , $ms.ToArray() }
                return [Text.Encoding]::UTF8.GetString($ms.ToArray())
            } finally { $ms.Dispose(); $in.Dispose() }
        } finally { $rs.Close() }
    }
    catch {
        if ((Test-AppWebTimedOut $_.Exception) -and $_.Exception -isnot [TimeoutException]) {
            $site = try { ([Uri]$Url).Host } catch { 'The website' }   # a bad address still gets a plain message
            throw (New-Object TimeoutException("$site didn't answer within $TimeoutSec seconds. Check your connection, then try again.", $_.Exception))
        }
        throw
    }
}

# --- Text files, keeping their line endings, BOM and last newline ------------
function Read-TextFile([string]$Path) {
    <# A file as a list of lines that remembers how it was written, so writing it back changes nothing else. #>
    $doc = [pscustomobject]@{ Path = $Path; Lines = (New-Object 'System.Collections.Generic.List[string]'); Newline = "`n"; Bom = $false; EndsWithNewline = $true; Existed = $false; Changed = $false }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $doc }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $doc.Existed = $true
    $skip = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $doc.Bom = $true; $skip = 3 }
    $text = (New-Object Text.UTF8Encoding($false)).GetString($bytes, $skip, $bytes.Length - $skip)
    if ($text.Contains("`r`n")) { $doc.Newline = "`r`n" }
    $doc.EndsWithNewline = ($text.Length -eq 0) -or $text.EndsWith("`n")
    $parts = $text -split "`r?`n"
    $count = $parts.Count
    if ($doc.EndsWithNewline -and $count -gt 0) { $count-- }
    for ($i = 0; $i -lt $count; $i++) { $doc.Lines.Add($parts[$i]) }
    return $doc
}

function Get-TextFileBytes($Doc) {
    $text = ($Doc.Lines -join $Doc.Newline)
    if ($Doc.EndsWithNewline -and $Doc.Lines.Count) { $text += $Doc.Newline }
    $body = (New-Object Text.UTF8Encoding($false)).GetBytes($text)
    if (-not $Doc.Bom) { return , $body }
    return , ([byte[]](0xEF, 0xBB, 0xBF) + $body)
}

function Write-TextFile($Doc) {
    Assert-SafeWrite $Doc.Path
    [IO.File]::WriteAllBytes($Doc.Path, (Get-TextFileBytes $Doc))
}

function Assert-SafeWrite([string]$Path) {
    <# Test mode: never write anything outside %TEMP%. #>
    if (-not $script:TestMode -and -not $script:DemoMode) { return }
    $full = [IO.Path]::GetFullPath($Path)
    $temp = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\'
    if (-not $full.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase)) { throw "Test mode: refusing to write outside the temporary folder: $Path" }
}

# --- .env files -------------------------------------------------------------
function ConvertFrom-EnvValue([string]$Raw) {
    <# The value part of NAME=value: quotes taken off, an unquoted value's " # comment" dropped. #>
    $v = $Raw.Trim()
    if ($v.Length -ge 2 -and $v[0] -eq '"') {
        $end = $v.IndexOf('"', 1)
        while ($end -gt 0 -and $v[$end - 1] -eq '\') { $end = $v.IndexOf('"', $end + 1) }
        if ($end -gt 0) { return ($v.Substring(1, $end - 1) -replace '\\"', '"') }
    }
    if ($v.Length -ge 2 -and $v[0] -eq "'") {
        $end = $v.IndexOf("'", 1)
        if ($end -gt 0) { return $v.Substring(1, $end - 1) }
    }
    $hash = [regex]::Match($v, '\s+#')
    if ($hash.Success) { $v = $v.Substring(0, $hash.Index) }
    return $v.Trim()
}

function Get-EnvValues($Doc) {
    <# NAME -> value for every NAME=value line (the last one wins, as in docker compose). #>
    $vals = @{}
    foreach ($line in $Doc.Lines) {
        if ($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$') { $vals[$Matches[1]] = ConvertFrom-EnvValue $Matches[2] }
    }
    return $vals
}

function Find-EnvLine($Doc, [string]$Name) {
    $found = -1
    for ($i = 0; $i -lt $Doc.Lines.Count; $i++) {
        if ($Doc.Lines[$i] -match "^\s*(?:export\s+)?$([regex]::Escape($Name))\s*=") { $found = $i }
    }
    return $found
}

function Format-EnvValue([string]$Value) {
    if ($Value -match '[\s#"''$]') { return '"' + ($Value -replace '"', '\"') + '"' }
    return $Value
}

function Set-EnvValue {
    <# Sets NAME=value in a .env document: changes the line if it's there (keeping an inline comment),
       otherwise adds it after the -After variable's line (or at the end). Returns a line saying what changed, or ''. #>
    param($Doc, [string]$Name, [string]$Value, [string]$After)
    $i = Find-EnvLine $Doc $Name
    $label = Split-Path -Leaf $Doc.Path
    if ($i -ge 0) {
        $line = $Doc.Lines[$i]
        [void]($line -match '^(\s*(?:export\s+)?[A-Za-z_][A-Za-z0-9_]*\s*=)(.*)$')
        $prefix = $Matches[1]; $raw = $Matches[2]
        $old = ConvertFrom-EnvValue $raw
        if ($old -ceq $Value) { return '' }
        $comment = ''
        $t = $raw.Trim()
        if ($t -and $t[0] -ne '"' -and $t[0] -ne "'") { $m = [regex]::Match($raw, '\s+#.*$'); if ($m.Success) { $comment = $m.Value } }
        $Doc.Lines[$i] = $prefix + (Format-EnvValue $Value) + $comment
        $Doc.Changed = $true
        return "${label}: $Name=$old  ->  $Name=$Value"
    }
    $newLine = "$Name=$(Format-EnvValue $Value)"
    $at = if ($After) { Find-EnvLine $Doc $After } else { -1 }
    if ($at -ge 0) { $Doc.Lines.Insert($at + 1, $newLine) } else { $Doc.Lines.Add($newLine) }
    $Doc.Changed = $true
    return "${label}: add $newLine"
}

function Remove-EnvValue($Doc, [string]$Name) {
    $i = Find-EnvLine $Doc $Name
    if ($i -lt 0) { return '' }
    $old = $Doc.Lines[$i]
    $Doc.Lines.RemoveAt($i)
    $Doc.Changed = $true
    return "$(Split-Path -Leaf $Doc.Path): take out $($old.Trim())"
}

function Test-MasterFolder([string]$Folder) {
    <# A "master" folder holds Env_* templates (Env_Windows, Env_Linux ...) and no .env of its own:
       a .env must never be written there. #>
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $false }
    if (Test-Path -LiteralPath (Join-Path $Folder '.env') -PathType Leaf) { return $false }
    return [bool](@(Get-ChildItem -LiteralPath $Folder -Filter 'Env_*' -File -ErrorAction SilentlyContinue).Count)
}

function Get-EnvTemplates([string]$Folder) {
    return @(Get-ChildItem -LiteralPath $Folder -Filter 'Env_*' -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { $_.FullName })
}

# --- Compose ${VARIABLES} -----------------------------------------------------
function Resolve-ComposeText {
    <# Fills in ${NAME}, ${NAME:-default}, ${NAME-default}, ${NAME:+alt}, ${NAME:?message}, $NAME and $$
       the way docker compose does, from a NAME -> value table (the .env file). #>
    param([string]$Text, [hashtable]$Vars, [int]$Depth = 0)
    if ($null -eq $Text) { return '' }
    if ($Depth -gt 10 -or $Text.IndexOf('$') -lt 0) { return $Text }
    $sb = New-Object Text.StringBuilder
    $i = 0
    while ($i -lt $Text.Length) {
        $c = $Text[$i]
        if ($c -ne '$' -or $i + 1 -ge $Text.Length) { [void]$sb.Append($c); $i++; continue }
        $n = $Text[$i + 1]
        if ($n -eq '$') { [void]$sb.Append('$'); $i += 2; continue }
        if ($n -eq '{') {
            $level = 1; $j = $i + 2
            while ($j -lt $Text.Length -and $level -gt 0) { if ($Text[$j] -eq '{') { $level++ } elseif ($Text[$j] -eq '}') { $level-- }; if ($level -gt 0) { $j++ } }
            if ($level -ne 0) { [void]$sb.Append($Text.Substring($i)); break }
            $inner = $Text.Substring($i + 2, $j - $i - 2)
            $m = [regex]::Match($inner, '^([A-Za-z_][A-Za-z0-9_]*)(:?[-+?])?(.*)$', 'Singleline')
            if ($m.Success) {
                $name = $m.Groups[1].Value; $op = $m.Groups[2].Value; $rest = $m.Groups[3].Value
                $has = $Vars.ContainsKey($name); $val = if ($has) { [string]$Vars[$name] } else { '' }
                $out = switch ($op) {
                    ':-' { if ($val) { $val } else { Resolve-ComposeText $rest $Vars ($Depth + 1) } }
                    '-' { if ($has) { $val } else { Resolve-ComposeText $rest $Vars ($Depth + 1) } }
                    ':+' { if ($val) { Resolve-ComposeText $rest $Vars ($Depth + 1) } else { '' } }
                    '+' { if ($has) { Resolve-ComposeText $rest $Vars ($Depth + 1) } else { '' } }
                    default { $val }
                }
                [void]$sb.Append($out)
            }
            $i = $j + 1; continue
        }
        $m = [regex]::Match($Text.Substring($i + 1), '^[A-Za-z_][A-Za-z0-9_]*')
        if ($m.Success) { [void]$sb.Append([string]$Vars[$m.Value]); $i += 1 + $m.Length; continue }
        [void]$sb.Append('$'); $i++
    }
    return $sb.ToString()
}

function Get-VariableChain([string]$Raw) {
    <# How a value like ${THEME_RADARR:-${THEME}} is made: the variables in the order they're tried
       (THEME_RADARR, THEME) and the written-in default at the end, if any. Kind: var, literal or complex. #>
    $vars = New-Object System.Collections.Generic.List[string]
    $t = $Raw.Trim()
    $default = $null
    while ($true) {
        $m = [regex]::Match($t, '^\$\{([A-Za-z_][A-Za-z0-9_]*)(?::?-(.*))?\}$', 'Singleline')
        if ($m.Success) {
            $vars.Add($m.Groups[1].Value)
            if (-not $m.Groups[2].Success) { break }
            $t = $m.Groups[2].Value
            if ($t.IndexOf('$') -lt 0) { $default = $t; break }
            continue
        }
        $m = [regex]::Match($t, '^\$([A-Za-z_][A-Za-z0-9_]*)$')
        if ($m.Success) { $vars.Add($m.Groups[1].Value); break }
        if ($vars.Count -eq 0 -and $t.IndexOf('$') -lt 0) { return [pscustomobject]@{ Kind = 'literal'; Vars = @(); Default = $t } }
        return [pscustomobject]@{ Kind = 'complex'; Vars = @($vars); Default = $null }
    }
    return [pscustomobject]@{ Kind = 'var'; Vars = @($vars); Default = $default }
}

function Get-UsedVariable($Chain, [hashtable]$Vars) {
    <# The variable that actually gives the value now: the first one in the chain that is set (not empty),
       or the last one (the shared one) when none is. #>
    if ($Chain.Kind -ne 'var') { return $null }
    foreach ($v in $Chain.Vars) { if ($Vars.ContainsKey($v) -and [string]$Vars[$v]) { return $v } }
    return $Chain.Vars[-1]
}

# --- Compose files ------------------------------------------------------------
function Get-Indent([string]$Line) { return $Line.Length - $Line.TrimStart(' ').Length }

function Test-ContentLine([string]$Line) { $t = $Line.Trim(); return ($t.Length -gt 0 -and -not $t.StartsWith('#')) }

function ConvertFrom-YamlScalar([string]$Raw) {
    <# A plain, 'single' or "double" quoted YAML value, with a trailing # comment dropped. #>
    $v = $Raw.Trim()
    if ($v.StartsWith('"')) { $e = $v.LastIndexOf('"'); if ($e -gt 0) { return [pscustomobject]@{ Value = ($v.Substring(1, $e - 1) -replace '\\"', '"'); Quote = '"'; Comment = $v.Substring($e + 1) } } }
    if ($v.StartsWith("'")) { $e = $v.LastIndexOf("'"); if ($e -gt 0) { return [pscustomobject]@{ Value = ($v.Substring(1, $e - 1) -replace "''", "'"); Quote = "'"; Comment = $v.Substring($e + 1) } } }
    $m = [regex]::Match($v, '\s+#.*$')
    if ($m.Success) { return [pscustomobject]@{ Value = $v.Substring(0, $m.Index).TrimEnd(); Quote = ''; Comment = $m.Value } }
    return [pscustomobject]@{ Value = $v; Quote = ''; Comment = '' }
}

function Read-ComposeFile([string]$Path) {
    <# The services in a compose file, each with its image, container name, environment lines and volumes,
       and where each line is, so a single line can be changed without touching the rest. #>
    $doc = Read-TextFile $Path
    $services = New-Object System.Collections.Generic.List[object]
    $lines = $doc.Lines
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^services:\s*(#.*)?$') { $start = $i; break } }
    if ($start -lt 0) { return [pscustomobject]@{ Doc = $doc; Services = $services } }
    $svcIndent = -1
    $cur = $null
    $section = ''; $sectionIndent = -1; $keyIndent = -1
    $longVol = $null
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if (-not (Test-ContentLine $line)) { continue }
        $ind = Get-Indent $line
        if ($ind -eq 0) { break }   # the next top-level key (networks:, volumes: ...)
        if ($svcIndent -lt 0) { $svcIndent = $ind }
        if ($ind -eq $svcIndent) {
            if ($line -match '^\s*([A-Za-z0-9._-]+)\s*:\s*(#.*)?$') {
                $cur = [pscustomobject]@{ Name = $Matches[1]; Line = $i; Image = ''; ContainerName = ''; Env = (New-Object System.Collections.Generic.List[object]); Volumes = (New-Object System.Collections.Generic.List[object]); EnvLine = -1; EnvStyle = 'list'; EnvItemIndent = ''; EnvFile = $false; LastLine = $i; Duplicates = (New-Object System.Collections.Generic.List[string]) }
                $services.Add($cur)
                $section = ''; $keyIndent = -1
            }
            continue
        }
        if (-not $cur) { continue }
        $cur.LastLine = $i
        if ($keyIndent -lt 0) { $keyIndent = $ind }
        if ($ind -eq $keyIndent) {
            $section = ''; $longVol = $null
            if ($line -match '^\s*([A-Za-z0-9_]+)\s*:\s*(.*)$') {
                $key = $Matches[1]; $rest = $Matches[2]
                switch ($key) {
                    'image' { $cur.Image = (ConvertFrom-YamlScalar $rest).Value }
                    'container_name' { $cur.ContainerName = (ConvertFrom-YamlScalar $rest).Value }
                    'environment' { if (-not (ConvertFrom-YamlScalar $rest).Value) { $section = 'env'; $sectionIndent = -1; $cur.EnvLine = $i } }
                    'volumes' { if (-not (ConvertFrom-YamlScalar $rest).Value) { $section = 'vol'; $sectionIndent = -1 } }
                    'env_file' { $cur.EnvFile = $true }
                }
            }
            continue
        }
        if ($ind -lt $keyIndent) { $section = ''; continue }
        if ($section -eq 'env') {
            if ($sectionIndent -lt 0) { $sectionIndent = $ind }
            if ($ind -ne $sectionIndent) { continue }
            $item = $null
            if ($line -match '^(\s*)-\s+(.*)$') {
                $pad = $Matches[1]; $s = ConvertFrom-YamlScalar $Matches[2]
                $kv = $s.Value; $eq = $kv.IndexOf('=')
                $item = [pscustomobject]@{ Key = $(if ($eq -ge 0) { $kv.Substring(0, $eq) } else { $kv }); Value = $(if ($eq -ge 0) { $kv.Substring($eq + 1) } else { $null }); Line = $i; Style = 'list'; Quote = $s.Quote; Comment = $s.Comment; Pad = $pad }
                $cur.EnvStyle = 'list'
            } elseif ($line -match '^(\s*)([A-Za-z_][A-Za-z0-9_.-]*)\s*:\s*(.*)$') {
                $pad = $Matches[1]; $k = $Matches[2]; $s = ConvertFrom-YamlScalar $Matches[3]
                $item = [pscustomobject]@{ Key = $k; Value = $s.Value; Line = $i; Style = 'map'; Quote = $s.Quote; Comment = $s.Comment; Pad = $pad }
                $cur.EnvStyle = 'map'
            }
            if ($item) {
                $item.Key = $item.Key.Trim()
                # The same key twice (two DOCKER_MODS lines): docker compose uses only the last one.
                if ((@($cur.Env | Where-Object { $_.Key -ceq $item.Key }).Count) -and -not $cur.Duplicates.Contains($item.Key)) { $cur.Duplicates.Add($item.Key) }
                $cur.Env.Add($item); $cur.EnvItemIndent = $item.Pad
            }
            continue
        }
        if ($section -eq 'vol') {
            if ($sectionIndent -lt 0) { $sectionIndent = $ind }
            if ($ind -eq $sectionIndent -and $line -match '^\s*-\s+(.*)$') {
                $body = $Matches[1]
                if ($body -match '^\s*(type|source|target)\s*:\s*(.*)$') {
                    $longVol = [pscustomobject]@{ Source = ''; Target = ''; Line = $i; Long = $true }
                    $cur.Volumes.Add($longVol)
                    if ($Matches[1] -eq 'source') { $longVol.Source = (ConvertFrom-YamlScalar $Matches[2]).Value }
                    elseif ($Matches[1] -eq 'target') { $longVol.Target = (ConvertFrom-YamlScalar $Matches[2]).Value }
                } else {
                    $longVol = $null
                    $v = (ConvertFrom-YamlScalar $body).Value
                    $m = [regex]::Match($v, '^(.*):(/[^:]*)(:[A-Za-z,]+)?$')
                    if ($m.Success) { $cur.Volumes.Add([pscustomobject]@{ Source = $m.Groups[1].Value; Target = $m.Groups[2].Value; Line = $i; Long = $false }) }
                }
            } elseif ($longVol -and $line -match '^\s*(source|target)\s*:\s*(.*)$') {
                if ($Matches[1] -eq 'source') { $longVol.Source = (ConvertFrom-YamlScalar $Matches[2]).Value } else { $longVol.Target = (ConvertFrom-YamlScalar $Matches[2]).Value }
            }
        }
    }
    return [pscustomobject]@{ Doc = $doc; Services = $services }
}

function Get-EnvItem($Service, [string]$Key) {
    <# The environment line for Key. When a key is there twice, the last one: it's the one docker compose uses. #>
    $found = $null
    foreach ($e in $Service.Env) { if ($e.Key -ceq $Key) { $found = $e } }
    return $found
}

function Format-ComposeEnvLine($Item, [string]$Value) {
    $q = $Item.Quote
    if ($Item.Style -eq 'list') { return "$($Item.Pad)- $q$($Item.Key)=$Value$q$($Item.Comment)" }
    if (-not $q -and $Value -match '^[\[\]{}&*!|>''"%@`]|: | #') { $q = '"' }
    return "$($Item.Pad)$($Item.Key): $q$Value$q$($Item.Comment)"
}

function Set-ComposeEnv {
    <# Changes one environment line of a service, or adds it after -AfterKey's line. Returns what changed, or ''. #>
    param($Compose, $Service, [string]$Key, [string]$Value, [string]$AfterKey = 'TP_THEME')
    $doc = $Compose.Doc
    $item = Get-EnvItem $Service $Key
    if ($item) {
        if ($item.Value -ceq $Value) { return '' }
        $old = $item.Value
        $doc.Lines[$item.Line] = Format-ComposeEnvLine $item $Value
        $item.Value = $Value
        $doc.Changed = $true
        return "$(Split-Path -Leaf $doc.Path), $($Service.Name): $Key=$old  ->  $Key=$Value"
    }
    $after = Get-EnvItem $Service $AfterKey
    if (-not $after -and $Service.Env.Count) { $after = $Service.Env[$Service.Env.Count - 1] }
    if (-not $after) { throw "$($Service.Name) has no environment: section to add $Key to." }
    $new = [pscustomobject]@{ Key = $Key; Value = $Value; Line = $after.Line + 1; Style = $after.Style; Quote = ''; Comment = ''; Pad = $after.Pad }
    $doc.Lines.Insert($after.Line + 1, (Format-ComposeEnvLine $new $Value))
    # Every line below moves down one.
    foreach ($s in $Compose.Services) {
        if ($s.Line -gt $after.Line) { $s.Line++ }
        if ($s.LastLine -ge $after.Line) { $s.LastLine++ }
        if ($s.EnvLine -gt $after.Line) { $s.EnvLine++ }
        foreach ($e in $s.Env) { if ($e.Line -gt $after.Line) { $e.Line++ } }
        foreach ($v in $s.Volumes) { if ($v.Line -gt $after.Line) { $v.Line++ } }
    }
    $Service.Env.Insert($Service.Env.IndexOf($after) + 1, $new)
    $doc.Changed = $true
    return "$(Split-Path -Leaf $doc.Path), $($Service.Name): add $Key=$Value"
}

function Get-ThemedServices {
    <# Every service theme.park themes, with how (linuxserver mod or hotio script), its theme now
       (worked out from the .env), the variable it uses, its add-ons and, for hotio, where its script is. #>
    param($Compose, [hashtable]$Vars, [string]$ComposeDir)
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($s in $Compose.Services) {
        $tp = Get-EnvItem $s 'TP_THEME'
        $mods = Get-EnvItem $s 'DOCKER_MODS'
        $hotio = Get-EnvItem $s 'TP_HOTIO'
        $vol = $null
        foreach ($v in $s.Volumes) { if ($v.Target -eq $script:HotioTarget) { $vol = $v } }
        $modApp = ''
        if ($mods -and $mods.Value) {
            $mv = Resolve-ComposeText $mods.Value $Vars
            $m = [regex]::Match($mv, 'theme\.park:([A-Za-z0-9_.-]+)')
            if ($m.Success) { $modApp = $m.Groups[1].Value }
        }
        $isHotio = ($hotio -and (Resolve-ComposeText ([string]$hotio.Value) $Vars) -match '^(?i:true|1|yes)$') -or $vol
        if (-not $tp -and -not $modApp -and -not $isHotio) { continue }
        $kind = if ($modApp) { 'mod' } elseif ($isHotio) { 'hotio' } else { 'other' }
        $app = $modApp
        $scriptPath = ''
        if ($vol) {
            $src = Resolve-ComposeText $vol.Source $Vars
            $leaf = ($src -split '[\\/]')[-1]
            if (-not $app -and $leaf -match '^98-themepark-(.+)$') { $app = $Matches[1] }
            if ($src -match '^\.{1,2}[\\/]' -and $ComposeDir) { $src = Join-Path $ComposeDir $src }
            $scriptPath = $src
        }
        if (-not $app -and $s.Image) { $app = (($s.Image -split '/')[-1] -split '[:@]')[0] }
        if (-not $app) { $app = $s.Name }
        $raw = if ($tp) { [string]$tp.Value } else { '' }
        $chain = if ($tp) { Get-VariableChain $raw } else { [pscustomobject]@{ Kind = 'none'; Vars = @(); Default = $null } }
        $theme = if ($tp) { Resolve-ComposeText $raw $Vars } else { '' }
        if (-not $theme -and $kind -ne 'other') { $theme = 'organizr' }   # theme.park's own default when TP_THEME is empty
        $comm = Get-EnvItem $s 'TP_COMMUNITY_THEME'
        $addon = Get-EnvItem $s 'TP_ADDON'
        $out.Add([pscustomobject]@{
            Service = $s; Name = $s.Name; App = $app.ToLowerInvariant(); Kind = $kind
            ThemeRaw = $raw; Chain = $chain; Theme = $theme.Trim().ToLowerInvariant(); UsedVar = (Get-UsedVariable $chain $Vars)
            OwnVar = ($chain.Kind -eq 'var' -and $chain.Vars.Count -gt 1 -and $Vars.ContainsKey($chain.Vars[0]) -and [string]$Vars[$chain.Vars[0]])
            Community = ($comm -and (Resolve-ComposeText ([string]$comm.Value) $Vars) -match '^(?i:true|1|yes)$')
            AddonRaw = $(if ($addon) { [string]$addon.Value } else { '' }); Addons = @($(if ($addon) { (Resolve-ComposeText ([string]$addon.Value) $Vars) -split '\|' | ForEach-Object { $_.Trim() } | Where-Object { $_ } }))
            ScriptPath = $scriptPath; ContainerName = $s.ContainerName; Image = $s.Image; EnvFileUsed = $s.EnvFile
            Duplicates = @($s.Duplicates)
        })
    }
    return $out
}

function Get-OwnVariableName([string]$Service, [string]$Shared = 'THEME') {
    <# THEME_RADARR for radarr: the variable "Different theme for this app" adds. #>
    return ($Shared + '_' + ($Service.ToUpperInvariant() -replace '[^A-Z0-9]', '_'))
}

function Get-CommunityExpression($Chain) {
    <# TP_COMMUNITY_THEME's value to go with a TP_THEME variable chain: ${THEME_RADARR_COMMUNITY:-${THEME_COMMUNITY:-false}}. #>
    $expr = 'false'
    for ($i = $Chain.Vars.Count - 1; $i -ge 0; $i--) { $expr = '${' + $Chain.Vars[$i] + '_COMMUNITY:-' + $expr + '}' }
    return $expr
}

# --- Working out a change (a plan), then making it -----------------------------
function New-ChangePlan {
    <# An empty plan: the files it will change (kept in memory until Invoke-ChangePlan), what it says it
       will do, the containers to recreate, and Jellyfin's new CSS. #>
    param([string]$Title)
    return [pscustomobject]@{ Title = $Title; Docs = [ordered]@{}; Binary = [ordered]@{}; Lines = (New-Object System.Collections.Generic.List[string]); Warnings = (New-Object System.Collections.Generic.List[string]); Recreate = (New-Object System.Collections.Generic.List[string]); Jellyfin = $null; ComposeEdits = 0; Error = ''; Theme = '' }
}

function Add-PlanLine($Plan, [string]$Line) { if ($Line) { $Plan.Lines.Add($Line) } }

function Get-PlanDoc($Plan, [string]$Path) {
    if (-not $Plan.Docs.Contains($Path)) { $Plan.Docs[$Path] = Read-TextFile $Path }
    return $Plan.Docs[$Path]
}

function Get-ThemeTargets {
    <# Which env documents a theme variable goes in: the .env file, or (in a master folder, only when asked)
       every Env_* template. Sets $Plan.Error when the .env would land in a master folder. #>
    param($Plan, [string]$EnvPath, [switch]$UseTemplates)
    $folder = Split-Path -Parent $EnvPath
    if ($UseTemplates) {
        $t = Get-EnvTemplates $folder
        if (-not $t.Count) { $Plan.Error = "There are no Env_* files in $folder."; return @() }
        return @($t | ForEach-Object { Get-PlanDoc $Plan $_ })
    }
    if (-not (Test-Path -LiteralPath $EnvPath -PathType Leaf) -and (Test-MasterFolder $folder)) {
        $Plan.Error = 'master'
        return @()
    }
    return @(Get-PlanDoc $Plan $EnvPath)
}

function Add-ThemeChanges {
    <# Adds to a plan: set Theme for the given apps. With -OwnTheme, each app gets its own variable
       (THEME_<APP>, and its TP_THEME line becomes ${THEME_<APP>:-${THEME}}). Community themes also
       get TP_COMMUNITY_THEME. Written-in values (TP_THEME=nord) are changed in the compose file. #>
    param($Plan, $Compose, [hashtable]$Vars, $Services, [string]$Theme, [bool]$Community, [string]$EnvPath, [switch]$OwnTheme, [switch]$UseTemplates, $AllServices)
    $targets = Get-ThemeTargets $Plan $EnvPath -UseTemplates:$UseTemplates
    if ($Plan.Error) { return }
    $Plan.Theme = $Theme
    $setVars = @{}
    foreach ($t in $Services) {
        $s = $t.Service
        $chain = $t.Chain
        if ($chain.Kind -eq 'none') {
            # Themed but no TP_THEME line yet: add one using the shared variable.
            $Plan.ComposeEdits++
            Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_THEME' '${THEME}' 'DOCKER_MODS')
            $chain = Get-VariableChain '${THEME}'
        }
        if ($chain.Kind -eq 'complex') { $Plan.Warnings.Add("$($t.Name): TP_THEME=$($t.ThemeRaw) is too complicated to change safely, so it's left alone."); continue }
        if ($chain.Kind -eq 'literal') {
            $Plan.ComposeEdits++
            Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_THEME' $Theme)
            $cItem = Get-EnvItem $s 'TP_COMMUNITY_THEME'
            if ($Community -or $cItem) {
                $before = $Plan.Lines.Count
                Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_COMMUNITY_THEME' $(if ($Community) { 'true' } else { 'false' }))
                if ($Plan.Lines.Count -gt $before) { $Plan.ComposeEdits++ }
            }
            if (-not $Plan.Recreate.Contains($t.Name)) { $Plan.Recreate.Add($t.Name) }
            continue
        }
        $var = Get-UsedVariable $chain $Vars
        if ($OwnTheme) {
            $shared = $chain.Vars[-1]
            $own = if ($chain.Vars.Count -gt 1) { $chain.Vars[0] } else { Get-OwnVariableName $t.Name $shared }
            if ($chain.Vars.Count -eq 1) {
                $newChain = Get-VariableChain ('${' + $own + ':-${' + $shared + '}}')
                $Plan.ComposeEdits++
                Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_THEME' ('${' + $own + ':-${' + $shared + '}}'))
                $chain = $newChain
            }
            $var = $own
            $setVars[$own] = @{ Value = $Theme; After = $shared }
        } else {
            $setVars[$var] = @{ Value = $Theme; After = '' }
        }
        # Community themes need TP_COMMUNITY_THEME=true; it follows the same variables, with _COMMUNITY on the end.
        $cItem = Get-EnvItem $s 'TP_COMMUNITY_THEME'
        if ($Community -or $cItem) {
            if (-not $cItem) {
                $Plan.ComposeEdits++
                Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_COMMUNITY_THEME' (Get-CommunityExpression $chain))
                $cItem = Get-EnvItem $s 'TP_COMMUNITY_THEME'
            }
            $cChain = Get-VariableChain ([string]$cItem.Value)
            if ($OwnTheme -and $cChain.Kind -eq 'var' -and $cChain.Vars.Count -lt $chain.Vars.Count) {
                # The app gets its own theme, so it needs its own community switch too.
                $Plan.ComposeEdits++
                Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_COMMUNITY_THEME' (Get-CommunityExpression $chain))
                $cChain = Get-VariableChain (Get-CommunityExpression $chain)
            }
            if ($cChain.Kind -eq 'literal') {
                $before = $Plan.Lines.Count
                Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_COMMUNITY_THEME' $(if ($Community) { 'true' } else { 'false' }))
                if ($Plan.Lines.Count -gt $before) { $Plan.ComposeEdits++ }
            } elseif ($cChain.Kind -eq 'var') {
                # The community switch at the same step of the chain as the theme variable being set.
                $pos = [array]::IndexOf(@($chain.Vars), $var)
                $cVar = if ($pos -ge 0 -and $cChain.Vars.Count -eq $chain.Vars.Count) { $cChain.Vars[$pos] } elseif ($OwnTheme) { $cChain.Vars[0] } else { Get-UsedVariable $cChain $Vars }
                if ($cVar) { $setVars[$cVar] = @{ Value = $(if ($Community) { 'true' } else { 'false' }); After = $var } }
            }
        }
        if (-not $Plan.Recreate.Contains($t.Name)) { $Plan.Recreate.Add($t.Name) }
    }
    foreach ($doc in $targets) {
        foreach ($k in @($setVars.Keys | Sort-Object { $_.Length })) {
            $after = $setVars[$k].After
            if (-not $after -and $k -match '^(.+)_COMMUNITY$') { $after = $Matches[1] }
            Add-PlanLine $Plan (Set-EnvValue $doc $k $setVars[$k].Value $after)
        }
    }
    # Apps that weren't ticked but use a variable that is changing change too: say so.
    if ($AllServices -and -not $OwnTheme) {
        $names = @($Services | ForEach-Object { $_.Name })
        $also = @($AllServices | Where-Object { $_.Name -notin $names -and $_.UsedVar -and $setVars.ContainsKey($_.UsedVar) } | ForEach-Object { $_.Name })
        if ($also.Count) {
            $Plan.Warnings.Add("Not ticked, but these use the same variable, so they change too when they're next recreated: $($also -join ', '). Give them a theme of their own to keep theirs.")
        }
    }
}

function Add-SharedAgainChanges {
    <# "Back to the shared theme": takes THEME_<APP> (and its _COMMUNITY) out of the .env, so the app
       follows THEME again. The compose line keeps its ${THEME_<APP>:-${THEME}}, which then falls back. #>
    param($Plan, $Services, [string]$EnvPath, [switch]$UseTemplates)
    $targets = Get-ThemeTargets $Plan $EnvPath -UseTemplates:$UseTemplates
    if ($Plan.Error) { return }
    foreach ($t in $Services) {
        if ($t.Chain.Kind -ne 'var' -or $t.Chain.Vars.Count -lt 2) { continue }
        $own = $t.Chain.Vars[0]
        foreach ($doc in $targets) {
            Add-PlanLine $Plan (Remove-EnvValue $doc $own)
            Add-PlanLine $Plan (Remove-EnvValue $doc "$($own)_COMMUNITY")
        }
        if (-not $Plan.Recreate.Contains($t.Name)) { $Plan.Recreate.Add($t.Name) }
    }
}

function Add-AddonChanges {
    <# Sets one app's theme.park add-ons (TP_ADDON, | between them). A ${VARIABLE} value is set in the .env;
       a written-in one, or none yet, is changed in the compose file. #>
    param($Plan, $Compose, [hashtable]$Vars, $Target, [string[]]$Addons, [string]$EnvPath, [switch]$UseTemplates)
    $value = ($Addons | Where-Object { $_ }) -join '|'
    $s = $Target.Service
    $item = Get-EnvItem $s 'TP_ADDON'
    $chain = if ($item) { Get-VariableChain ([string]$item.Value) } else { $null }
    if ($chain -and $chain.Kind -eq 'var') {
        $targets = Get-ThemeTargets $Plan $EnvPath -UseTemplates:$UseTemplates
        if ($Plan.Error) { return }
        $var = Get-UsedVariable $chain $Vars
        foreach ($doc in $targets) { Add-PlanLine $Plan (Set-EnvValue $doc $var $value) }
    } elseif ($chain -and $chain.Kind -eq 'complex') {
        $Plan.Warnings.Add("$($Target.Name): TP_ADDON=$($item.Value) is too complicated to change safely, so it's left alone."); return
    } elseif (-not $item -and -not $value) { return }
    else {
        $before = $Plan.Lines.Count
        Add-PlanLine $Plan (Set-ComposeEnv $Compose $s 'TP_ADDON' $value)
        if ($Plan.Lines.Count -gt $before) { $Plan.ComposeEdits++ }
    }
    if ($Plan.Lines.Count -and -not $Plan.Recreate.Contains($Target.Name)) { $Plan.Recreate.Add($Target.Name) }
}

function Invoke-ChangePlan {
    <# Backs up every file the plan changes (and Jellyfin's CSS) into a new history folder, then writes
       them. Returns the history folder. Jellyfin is set by the caller-supplied -SetCss scriptblock. #>
    param($Plan, [scriptblock]$SetCss)
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH-mm-ss')
    $dir = Join-Path $script:HistoryDir $stamp
    $n = 1
    while (Test-Path -LiteralPath $dir) { $n++; $dir = Join-Path $script:HistoryDir "$stamp ($n)" }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $files = New-Object System.Collections.Generic.List[object]
    $i = 0
    $paths = @(@($Plan.Docs.Keys | Where-Object { $Plan.Docs[$_].Changed }) + @($Plan.Binary.Keys))
    foreach ($p in $paths) {
        $i++
        $copy = "$i - $(Split-Path -Leaf $p)"
        $existed = Test-Path -LiteralPath $p -PathType Leaf
        if ($existed) { Copy-Item -LiteralPath $p -Destination (Join-Path $dir $copy) -Force }
        $files.Add([ordered]@{ Path = $p; Copy = $copy; Existed = $existed })
    }
    $manifest = [ordered]@{ When = (Get-Date).ToString('s'); Title = $Plan.Title; Theme = $Plan.Theme; Files = $files.ToArray(); Recreate = $Plan.Recreate.ToArray(); Jellyfin = $null; Undone = $false }
    if ($Plan.Jellyfin) {
        [IO.File]::WriteAllText((Join-Path $dir 'jellyfin-custom.css'), [string]$Plan.Jellyfin.Old, (New-Object Text.UTF8Encoding($false)))
        $manifest.Jellyfin = [ordered]@{ Url = $Plan.Jellyfin.Url; Copy = 'jellyfin-custom.css' }
    }
    Save-Manifest $dir $manifest
    foreach ($p in $Plan.Docs.Keys) { if ($Plan.Docs[$p].Changed) { Write-TextFile $Plan.Docs[$p] } }
    foreach ($p in $Plan.Binary.Keys) { Assert-SafeWrite $p; [IO.File]::WriteAllBytes($p, [byte[]]$Plan.Binary[$p]) }
    if ($Plan.Jellyfin -and $SetCss) { & $SetCss $Plan.Jellyfin.New }
    Write-AppLog "Changed: $($Plan.Title). Backup in $dir"
    foreach ($l in $Plan.Lines) { Write-AppLog "  $l" }
    return $dir
}

function Save-Manifest([string]$Dir, $Manifest) {
    $json = ConvertTo-Json -InputObject ([pscustomobject]$Manifest) -Depth 6
    [IO.File]::WriteAllText((Join-Path $Dir 'manifest.json'), $json, (New-Object Text.UTF8Encoding($false)))
}

function Get-LastChange {
    <# The newest backup that hasn't been undone, as @{ Dir; Manifest }, or $null. #>
    $dirs = @(Get-ChildItem -LiteralPath $script:HistoryDir -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    foreach ($d in $dirs) {
        $mf = Join-Path $d.FullName 'manifest.json'
        if (-not (Test-Path -LiteralPath $mf)) { continue }
        try { $m = Get-Content -LiteralPath $mf -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Write-AppLog "Skipped a damaged backup: $mf"; continue }
        if (-not $m.Undone) { return [pscustomobject]@{ Dir = $d.FullName; Manifest = $m } }
    }
    return $null
}

function Undo-Change {
    <# Puts back every file from a backup (deleting any file the change made), and Jellyfin's CSS through
       -SetCss. Marks the backup undone. Returns the lines saying what was put back. #>
    param($Last, [scriptblock]$SetCss)
    $done = New-Object System.Collections.Generic.List[string]
    foreach ($f in @($Last.Manifest.Files)) {
        if ($f.Existed) {
            Assert-SafeWrite $f.Path
            Copy-Item -LiteralPath (Join-Path $Last.Dir $f.Copy) -Destination $f.Path -Force
            $done.Add("Put back $($f.Path)")
        } elseif (Test-Path -LiteralPath $f.Path) {
            Assert-SafeWrite $f.Path
            Remove-Item -LiteralPath $f.Path -Force
            $done.Add("Took away $($f.Path) (the change made it)")
        }
    }
    if ($Last.Manifest.Jellyfin -and $SetCss) {
        $old = [IO.File]::ReadAllText((Join-Path $Last.Dir $Last.Manifest.Jellyfin.Copy))
        & $SetCss $old
        $done.Add("Put back Jellyfin's custom CSS")
    }
    $m = $Last.Manifest
    $m.Undone = $true
    Save-Manifest $Last.Dir $m
    Write-AppLog "Undone: $($m.Title) ($($Last.Dir))"
    return $done
}

# --- Jellyfin's custom CSS ------------------------------------------------------
function Get-JellyfinThemeCss([string]$Theme, [bool]$Community) {
    $type = if ($Community) { 'community-theme-options' } else { 'theme-options' }
    return @(
        $script:CssStart
        "@import url(`"$script:TpSite/css/base/jellyfin/jellyfin-base.css`");"
        "@import url(`"$script:TpSite/css/$type/$Theme.css`");"
        $script:CssEnd
    ) -join "`n"
}

function Set-CssBlock {
    <# Puts the theme.park block at the top of Jellyfin's custom CSS (an @import has to come before other
       rules), taking out the old block and any theme.park @import lines written by hand. Everything else stays. #>
    param([string]$Css, [string]$Block)
    $rest = Remove-CssBlock $Css
    if ($rest.Trim()) { return $Block + "`n" + $rest.TrimStart("`r", "`n") }
    return $Block + "`n"
}

function Remove-CssBlock([string]$Css) {
    if ($null -eq $Css) { $Css = '' }
    $s = $Css.IndexOf($script:CssStart)
    if ($s -ge 0) {
        $e = $Css.IndexOf($script:CssEnd, $s)
        if ($e -ge 0) { $Css = $Css.Substring(0, $s) + $Css.Substring($e + $script:CssEnd.Length).TrimStart("`r", "`n") }
    }
    $lines = $Css -split "`r?`n" | Where-Object { $_ -notmatch '^\s*@import\s+url\(\s*["'']?https?://[^)]*theme-park\.dev/css/(base/jellyfin/|theme-options/|community-theme-options/)[^)]*\)\s*;?\s*$' }
    return ($lines -join "`n")
}

function Get-CssTheme([string]$Css) {
    <# The theme.park theme Jellyfin's CSS uses now (or ''), and whether it's a community theme. #>
    $m = [regex]::Match([string]$Css, 'theme-park\.dev/css/(community-)?theme-options/([A-Za-z0-9_-]+)\.css')
    if ($m.Success) { return [pscustomobject]@{ Theme = $m.Groups[2].Value.ToLowerInvariant(); Community = $m.Groups[1].Success } }
    return [pscustomobject]@{ Theme = ''; Community = $false }
}

function Get-JellyfinBranding([string]$Url, [string]$Key) {
    <# Jellyfin's branding settings (CustomCss, LoginDisclaimer, SplashscreenEnabled). #>
    if ($script:DemoMode) { return [pscustomobject]@{ LoginDisclaimer = ''; CustomCss = [IO.File]::ReadAllText((Join-Path $script:DataDir 'demo-jellyfin.css')); SplashscreenEnabled = $false } }   # the demo's pretend Jellyfin
    Assert-SafeServer $Url
    $json = Invoke-AppWebRequest -Url ($Url.TrimEnd('/') + '/System/Configuration/branding') -Headers @{ Authorization = "MediaBrowser Token=`"$Key`""; Accept = 'application/json' }
    return ($json | ConvertFrom-Json)
}

function Set-JellyfinCss([string]$Url, [string]$Key, [string]$Css) {
    <# Saves CustomCss, keeping the other branding settings as they are, then reads it back to check. #>
    if ($script:DemoMode) { [IO.File]::WriteAllText((Join-Path $script:DataDir 'demo-jellyfin.css'), $Css, (New-Object Text.UTF8Encoding($false))); return }
    Assert-SafeServer $Url
    $b = Get-JellyfinBranding $Url $Key
    if ($b.PSObject.Properties['CustomCss']) { $b.CustomCss = $Css } else { $b | Add-Member -NotePropertyName CustomCss -NotePropertyValue $Css }
    $body = ConvertTo-Json -InputObject $b -Depth 5 -Compress
    [void](Invoke-AppWebRequest -Url ($Url.TrimEnd('/') + '/System/Configuration/branding') -Method 'POST' -Body $body -Headers @{ Authorization = "MediaBrowser Token=`"$Key`"" })
    $check = Get-JellyfinBranding $Url $Key
    if (([string]$check.CustomCss -replace "`r", '') -ne ($Css -replace "`r", '')) { throw "Jellyfin took the new CSS but reads back something else." }
}

function Assert-SafeServer([string]$Url) {
    if (-not $script:TestMode) { return }
    $h = try { ([Uri]$Url).Host } catch { '' }
    if ($h -notin '127.0.0.1', 'localhost') { throw "Test mode: only a Jellyfin on 127.0.0.1, not $Url" }
}

# --- theme.park's themes, colours and scripts ------------------------------------
function ConvertFrom-ThemesJson([string]$Json) {
    <# theme.park's themes.json as a catalogue: every theme (id, name, community or not, CSS path), the
       add-ons for each app, the apps it themes and the hotio/linuxserver script for each. #>
    $j = $Json | ConvertFrom-Json
    $themes = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($group in 'themes', 'community-themes') {
        if (-not $j.$group) { continue }
        foreach ($p in $j.$group.PSObject.Properties) {
            $url = [string]$p.Value.url
            $m = [regex]::Match($url, '/css/((?:community-)?theme-options)/([^/?#]+)\.css')
            if (-not $m.Success) { continue }
            $id = $m.Groups[2].Value.ToLowerInvariant()
            if ($seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            $themes.Add([pscustomobject]@{ Id = $id; Name = [string]$p.Name; Community = ($m.Groups[1].Value -like 'community*'); Path = "css/$($m.Groups[1].Value)/$($m.Groups[2].Value).css" })
        }
    }
    if (-not $themes.Count) { throw "theme.park's list has no themes in it." }
    $addons = @{}
    if ($j.addons) { foreach ($a in $j.addons.PSObject.Properties) { $addons[$a.Name] = @($a.Value.PSObject.Properties | ForEach-Object { $_.Name }) } }
    $mods = @{}
    if ($j.'docker-mods') { foreach ($d in $j.'docker-mods'.PSObject.Properties) { $mods[$d.Name] = [string]$d.Value } }
    $apps = @(); if ($j.applications) { $apps = @($j.applications.PSObject.Properties | ForEach-Object { $_.Name }) }
    return [pscustomobject]@{ Themes = @($themes | Sort-Object Community, Name); Addons = $addons; DockerMods = $mods; Apps = $apps; CheckedAt = ''; Source = ''; NewIds = @() }
}

function Get-BuiltInCatalogue {
    $themes = @()
    foreach ($id in $script:BuiltInThemes) { $themes += [pscustomobject]@{ Id = $id; Name = (Get-Culture).TextInfo.ToTitleCase($id); Community = $false; Path = "css/theme-options/$id.css" } }
    foreach ($id in $script:BuiltInCommunity) { $themes += [pscustomobject]@{ Id = $id; Name = (Get-Culture).TextInfo.ToTitleCase($id); Community = $true; Path = "css/community-theme-options/$id.css" } }
    return [pscustomobject]@{ Themes = $themes; Addons = @{}; DockerMods = @{}; Apps = @(); CheckedAt = ''; Source = 'built in'; NewIds = @() }
}

function Read-CachedCatalogue {
    $p = Join-Path $script:CacheDir 'themes.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try {
        $c = ConvertFrom-ThemesJson ([IO.File]::ReadAllText($p))
        $info = Join-Path $script:CacheDir 'checked.json'
        if (Test-Path -LiteralPath $info) {
            $i = Get-Content -LiteralPath $info -Raw -Encoding UTF8 | ConvertFrom-Json
            $c.CheckedAt = [string]$i.CheckedAt; $c.Source = [string]$i.Source; $c.NewIds = @($i.NewIds | Where-Object { $_ })
        }
        return $c
    } catch { Write-AppLog "The cached theme list couldn't be read: $($_.Exception.Message)"; return $null }
}

function Update-ThemeCatalogue {
    <# Fetches theme.park's current theme list (GitHub first, then theme-park.dev), and every theme's CSS,
       saving the last good copies in the cache. Notes which themes are new since the last check.
       Returns the catalogue; throws if neither site answers (the caller then uses the cache). #>
    $sources = @("$script:TpRaw/live/themes.json", "$script:TpSite/themes.json")
    $json = $null; $from = ''; $errs = @()
    foreach ($u in $sources) {
        try { $json = Invoke-AppWebRequest -Url $u; [void](ConvertFrom-ThemesJson $json); $from = $u; break }
        catch { $errs += "$(([Uri]$u).Host): $($_.Exception.Message)"; $json = $null }
    }
    if (-not $json) { throw "Couldn't get theme.park's theme list. $($errs -join ' ')" }
    $old = Read-CachedCatalogue
    $cat = ConvertFrom-ThemesJson $json
    $new = @()
    if ($old -and $old.Source -ne 'built in') {
        $had = @{}; foreach ($t in $old.Themes) { $had[$t.Id] = $true }
        $new = @($cat.Themes | Where-Object { -not $had.ContainsKey($_.Id) } | ForEach-Object { $_.Id })
        if (-not $new.Count) { $new = @($old.NewIds | Where-Object { $id = $_; $cat.Themes | Where-Object { $_.Id -eq $id } }) }   # still new until something newer comes
    }
    [IO.File]::WriteAllText((Join-Path $script:CacheDir 'themes.json'), $json, (New-Object Text.UTF8Encoding($false)))
    $cat.CheckedAt = (Get-Date).ToString('s'); $cat.Source = $from; $cat.NewIds = $new
    $info = [ordered]@{ CheckedAt = $cat.CheckedAt; Source = $from; NewIds = @($new) }
    [IO.File]::WriteAllText((Join-Path $script:CacheDir 'checked.json'), (ConvertTo-Json -InputObject ([pscustomobject]$info)), (New-Object Text.UTF8Encoding($false)))
    return $cat
}

function Update-ThemeCss {
    <# Fetches one theme's CSS (GitHub first, then theme-park.dev) into the cache. Returns the text. #>
    param($Theme)
    $cssDir = Join-Path $script:CacheDir 'css'
    if (-not (Test-Path -LiteralPath $cssDir)) { New-Item -ItemType Directory -Path $cssDir -Force | Out-Null }
    $text = $null
    foreach ($u in @("$script:TpRaw/live/$($Theme.Path)", "$script:TpSite/$($Theme.Path)")) {
        try { $text = Invoke-AppWebRequest -Url $u; if ($text -match '--main-bg-color') { break } } catch { $text = $null }
    }
    if (-not $text) { throw "Couldn't get $($Theme.Name)'s colours." }
    [IO.File]::WriteAllText((Join-Path $cssDir "$($Theme.Id).css"), $text, (New-Object Text.UTF8Encoding($false)))
    return $text
}

function Read-CachedThemeCss([string]$Id) {
    $p = Join-Path (Join-Path $script:CacheDir 'css') "$Id.css"
    if (Test-Path -LiteralPath $p) { return [IO.File]::ReadAllText($p) }
    return $null
}

function ConvertFrom-ThemeCss([string]$Css) {
    <# A theme's --variables (main-bg-color, button-color, text ...), with var(--x) filled in. #>
    $vars = @{}
    if (-not $Css) { return $vars }
    $clean = [regex]::Replace($Css, '/\*.*?\*/', '', 'Singleline')
    foreach ($m in [regex]::Matches($clean, '--([A-Za-z0-9-]+)\s*:\s*([^;]+);')) { if (-not $vars.ContainsKey($m.Groups[1].Value)) { $vars[$m.Groups[1].Value] = ($m.Groups[2].Value -replace '\s+', ' ').Trim() } }
    for ($pass = 0; $pass -lt 5; $pass++) {
        foreach ($k in @($vars.Keys)) {
            $vars[$k] = [regex]::Replace($vars[$k], 'var\(\s*--([A-Za-z0-9-]+)\s*\)', { param($mm) if ($vars.ContainsKey($mm.Groups[1].Value)) { $vars[$mm.Groups[1].Value] } else { $mm.Value } })
        }
    }
    return $vars
}

function Split-TopLevel([string]$Text, [char]$Sep = ',') {
    <# Splits at commas that aren't inside brackets. #>
    $parts = New-Object System.Collections.Generic.List[string]
    $level = 0; $startAt = 0
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $c = $Text[$i]
        if ($c -eq '(') { $level++ } elseif ($c -eq ')') { $level-- }
        elseif ($c -eq $Sep -and $level -eq 0) { $parts.Add($Text.Substring($startAt, $i - $startAt).Trim()); $startAt = $i + 1 }
    }
    $parts.Add($Text.Substring($startAt).Trim())
    return $parts
}

function ConvertFrom-CssColour([string]$Text) {
    <# #rgb, #rrggbb(aa), rgb()/rgba(), hsl()/hsla(), "r, g, b" (theme.park's accent colours) and a few
       names, as @{ A; R; G; B } (0-255), or $null. #>
    $t = $Text.Trim().ToLowerInvariant()
    $named = @{ black = '#000000'; white = '#ffffff'; transparent = '#00000000'; red = '#ff0000'; gray = '#808080'; grey = '#808080' }
    if ($named.ContainsKey($t)) { $t = $named[$t] }
    if ($t -match '^#([0-9a-f]{3,8})$') {
        $h = $Matches[1]
        if ($h.Length -in 3, 4) { $h = -join ($h.ToCharArray() | ForEach-Object { "$_$_" }) }
        if ($h.Length -notin 6, 8) { return $null }
        $a = if ($h.Length -eq 8) { [Convert]::ToInt32($h.Substring(6, 2), 16) } else { 255 }
        return [pscustomobject]@{ A = $a; R = [Convert]::ToInt32($h.Substring(0, 2), 16); G = [Convert]::ToInt32($h.Substring(2, 2), 16); B = [Convert]::ToInt32($h.Substring(4, 2), 16) }
    }
    $num = { param($s, [double]$max) $s = $s.Trim(); if ($s.EndsWith('%')) { return [double]$s.TrimEnd('%') / 100 * $max } return [double]$s }
    $alpha = { param($s) if ($null -eq $s -or -not $s.Trim()) { return 255 } $s = $s.Trim(); if ($s.EndsWith('%')) { return [int][Math]::Round([double]$s.TrimEnd('%') * 2.55) } return [int][Math]::Round([Math]::Min(1, [double]$s) * 255) }
    $clamp = { param([double]$v) [int][Math]::Max(0, [Math]::Min(255, [Math]::Round($v))) }
    try {
        if ($t -match '^rgba?\((.*)\)$') {
            $p = @($Matches[1] -split '[,/\s]+' | Where-Object { $_ })
            if ($p.Count -lt 3) { return $null }
            return [pscustomobject]@{ A = (& $alpha $(if ($p.Count -gt 3) { $p[3] } else { $null })); R = (& $clamp (& $num $p[0] 255)); G = (& $clamp (& $num $p[1] 255)); B = (& $clamp (& $num $p[2] 255)) }
        }
        if ($t -match '^hsla?\((.*)\)$') {
            $p = @($Matches[1] -split '[,/\s]+' | Where-Object { $_ })
            if ($p.Count -lt 3) { return $null }
            $h = ([double]($p[0] -replace 'deg', '') % 360 + 360) % 360 / 360
            $s = [double]$p[1].TrimEnd('%') / 100; $l = [double]$p[2].TrimEnd('%') / 100
            $q = if ($l -lt 0.5) { $l * (1 + $s) } else { $l + $s - $l * $s }
            $pp = 2 * $l - $q
            $hue = { param([double]$x) if ($x -lt 0) { $x += 1 } if ($x -gt 1) { $x -= 1 }
                if ($x -lt 1 / 6) { return $pp + ($q - $pp) * 6 * $x } if ($x -lt 1 / 2) { return $q } if ($x -lt 2 / 3) { return $pp + ($q - $pp) * (2 / 3 - $x) * 6 } return $pp }
            return [pscustomobject]@{ A = (& $alpha $(if ($p.Count -gt 3) { $p[3] } else { $null })); R = (& $clamp ((& $hue ($h + 1 / 3)) * 255)); G = (& $clamp ((& $hue $h) * 255)); B = (& $clamp ((& $hue ($h - 1 / 3)) * 255)) }
        }
        if ($t -match '^(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})$') { return [pscustomobject]@{ A = 255; R = (& $clamp $Matches[1]); G = (& $clamp $Matches[2]); B = (& $clamp $Matches[3]) } }
    } catch { return $null }
    return $null
}

function ConvertFrom-CssBackground([string]$Text) {
    <# A CSS background (colours, linear-gradient, radial-gradient, several layers, url() pictures) as a list
       of layers, top one first: @{ Kind = solid|linear|radial; Colour; Angle; Stops = @(@{ Colour; At }); X; Y }.
       Pictures are left out (they're only textures in theme.park's themes). #>
    $layers = New-Object System.Collections.Generic.List[object]
    if (-not $Text) { return $layers }
    foreach ($part in (Split-TopLevel $Text)) {
        $m = [regex]::Match($part, '^(repeating-)?(linear|radial)-gradient\((.*)\)', 'Singleline')
        if ($m.Success) {
            $gArgs = @(Split-TopLevel $m.Groups[3].Value)
            $layer = [pscustomobject]@{ Kind = $m.Groups[2].Value; Colour = $null; Angle = 180.0; X = 0.5; Y = 0.5; Stops = (New-Object System.Collections.Generic.List[object]) }
            $first = $gArgs[0].Trim().ToLowerInvariant()
            $isStop = [bool](ConvertFrom-CssColour (($first -split '\s+(?![^(]*\))')[0]))
            if (-not $isStop) {
                $gArgs = @($gArgs | Select-Object -Skip 1)
                if ($layer.Kind -eq 'linear') {
                    if ($first -match '^(-?[\d.]+)deg$') { $layer.Angle = [double]$Matches[1] }
                    elseif ($first -match '^(-?[\d.]+)turn$') { $layer.Angle = [double]$Matches[1] * 360 }
                    elseif ($first -match '^to\s+(.+)$') {
                        $w = $Matches[1]
                        $layer.Angle = [double]$(switch -Regex ($w) { '^top$' { 0; break } '^right$' { 90; break } '^bottom$' { 180; break } '^left$' { 270; break } 'top' { if ($w -match 'right') { 45 } else { 315 }; break } 'bottom' { if ($w -match 'right') { 135 } else { 225 }; break } default { 180 } })
                    }
                } else {
                    if ($first -match '\bat\s+(.+)$') {
                        $pos = $Matches[1] -split '\s+'
                        foreach ($w in $pos) {
                            switch -Regex ($w) { '^left$' { $layer.X = 0.0 } '^right$' { $layer.X = 1.0 } '^top$' { $layer.Y = 0.0 } '^bottom$' { $layer.Y = 1.0 } }
                        }
                        $pc = @($pos | Where-Object { $_ -match '^[\d.]+%$' })
                        if ($pc.Count -ge 1) { $layer.X = [double]$pc[0].TrimEnd('%') / 100 }
                        if ($pc.Count -ge 2) { $layer.Y = [double]$pc[1].TrimEnd('%') / 100 }
                    }
                }
            }
            $count = $gArgs.Count
            for ($i = 0; $i -lt $count; $i++) {
                $a = $gArgs[$i].Trim()
                $mm = [regex]::Match($a, '^(.*?\)|#[0-9A-Fa-f]+|[a-zA-Z]+)\s*([\d.]+%)?')
                if (-not $mm.Success) { continue }
                $c = ConvertFrom-CssColour $mm.Groups[1].Value
                if (-not $c) { continue }
                $at = if ($mm.Groups[2].Success) { [double]$mm.Groups[2].Value.TrimEnd('%') / 100 } elseif ($count -gt 1) { $i / ($count - 1) } else { 0 }
                $layer.Stops.Add([pscustomobject]@{ Colour = $c; At = $at })
            }
            if ($layer.Stops.Count) { $layers.Add($layer) }
            continue
        }
        if ($part -match '^url\(') { continue }
        $first = ($part -split '\s+(?![^(]*\))')[0]
        $c = ConvertFrom-CssColour $first
        if ($c) { $layers.Add([pscustomobject]@{ Kind = 'solid'; Colour = $c; Angle = 0; X = 0.5; Y = 0.5; Stops = @() }) }
    }
    return $layers
}

function Get-ThemeLook {
    <# What a preview needs from a theme's CSS: the page background (layers), panel and menu backgrounds,
       button colour and text, the accent, link, text and muted text colours, and the queue bar colour. #>
    param([string]$Css)
    $v = ConvertFrom-ThemeCss $Css
    $col = { param($k, $fallback) $c = $null; if ($v.ContainsKey($k)) { $c = ConvertFrom-CssColour $v[$k]; if (-not $c) { $l = @(ConvertFrom-CssBackground $v[$k]); if ($l.Count) { $c = $(if ($l[0].Kind -eq 'solid') { $l[0].Colour } else { $l[0].Stops[0].Colour }) } } }; if ($c) { $c } else { ConvertFrom-CssColour $fallback } }
    return [pscustomobject]@{
        Page   = @(ConvertFrom-CssBackground $(if ($v.ContainsKey('main-bg-color')) { $v['main-bg-color'] } else { '#1f1f1f' }))
        Panel  = @(ConvertFrom-CssBackground $(if ($v.ContainsKey('modal-bg-color')) { $v['modal-bg-color'] } else { '#333' }))
        Header = @(ConvertFrom-CssBackground $(if ($v.ContainsKey('modal-header-color')) { $v['modal-header-color'] } elseif ($v.ContainsKey('modal-bg-color')) { $v['modal-bg-color'] } else { '#333' }))
        Menu   = @(ConvertFrom-CssBackground $(if ($v.ContainsKey('drop-down-menu-bg')) { $v['drop-down-menu-bg'] } else { '#333' }))
        Button = (& $col 'button-color' '#2cabe3'); ButtonText = (& $col 'button-text' '#ffffff')
        Accent = (& $col 'accent-color' '#2cabe3'); Link = (& $col 'link-color' '#2cabe3')
        Text = (& $col 'text' '#dddddd'); Muted = (& $col 'text-muted' '#999999'); Queue = (& $col 'arr-queue-color' '#5cb85c')
        Known = ($v.Count -gt 0)
    }
}

function Get-HotioScriptUrls([string]$App, $Catalogue) {
    $u = @("$script:TpRaw/master/docker-mods/$App/root/etc/cont-init.d/98-themepark")
    if ($Catalogue -and $Catalogue.DockerMods.ContainsKey($App)) { $u += $Catalogue.DockerMods[$App] }
    return $u
}

function Get-LatestHotioScript([string]$App, $Catalogue) {
    <# The newest theme.park script for an app, as bytes (it's a Linux script: its line endings must stay as they are). #>
    foreach ($u in (Get-HotioScriptUrls $App $Catalogue)) {
        try { $b = Invoke-AppWebRequest -Url $u -Bytes; if ($b.Length -gt 20) { return , $b } } catch { Write-AppLog "No script at $u`: $($_.Exception.Message)" }
    }
    throw "theme.park has no script for $App (or didn't answer)."
}

function Compare-ScriptText([byte[]]$A, [byte[]]$B) {
    <# True when two scripts are the same, ignoring Windows/Linux line endings and a trailing newline. #>
    $ta = ([Text.Encoding]::UTF8.GetString($A) -replace "`r", '').TrimEnd()
    $tb = ([Text.Encoding]::UTF8.GetString($B) -replace "`r", '').TrimEnd()
    return ($ta -ceq $tb)
}

# --- Docker -------------------------------------------------------------------
function Get-DockerHostArgs([string]$DockerOn) {
    <# docker's own options for "Docker on": none for this PC, -H for an address (ssh://, tcp://, npipe://,
       unix://), --context for a context name. They go before the command (docker -H ssh://... compose up). #>
    $d = ([string]$DockerOn).Trim()
    if (-not $d) { return @() }
    if ($d -match '^[A-Za-z][A-Za-z0-9+.-]*://') { return @('-H', $d) }
    return @('--context', $d)
}

function Get-DockerLabel([string]$DockerOn) {
    <# "Docker on" in words, for messages. #>
    $d = ([string]$DockerOn).Trim()
    if (-not $d) { return "this PC's Docker" }
    if ($d -match '^ssh://(?:[^@/]+@)?([^:/]+)') { return "the Docker on $($Matches[1]) (over SSH)" }
    if ($d -match '^[A-Za-z][A-Za-z0-9+.-]*://') { return "the Docker at $d" }
    return "the Docker context ""$d"""
}

function ConvertFrom-PathMapText([string]$Text) {
    <# "NAS folder = PC folder" pairs, one per line or separated by ; (such as /volume1/homes/me = J:\).
       Longest NAS folder first, so the most exact one wins. #>
    $maps = New-Object System.Collections.Generic.List[object]
    foreach ($part in ([string]$Text -split '[;\r\n]+')) {
        $p = $part.Trim()
        if (-not $p) { continue }
        $eq = $p.IndexOf('=')
        if ($eq -lt 1) { continue }
        $remote = $p.Substring(0, $eq).Trim().Trim('"').TrimEnd('/')
        $local = $p.Substring($eq + 1).Trim().Trim('"').TrimEnd('\', '/')
        if (-not $remote.StartsWith('/') -or -not $local) { continue }
        $maps.Add([pscustomobject]@{ Remote = $remote; Local = $local })
    }
    return @($maps | Sort-Object { $_.Remote.Length } -Descending)
}

function Convert-HostPath([string]$Path, $Maps) {
    <# A path on the Docker machine (/volume1/homes/me/themes/x) as this PC sees it (J:\themes\x), using the
       path mappings. A path no mapping covers comes back as it is. #>
    if (-not $Path -or -not $Path.StartsWith('/')) { return $Path }
    foreach ($m in @($Maps)) {
        if (-not $m -or -not $m.Remote -or -not $m.Local) { continue }   # no mappings comes in as $null
        if ($Path -ceq $m.Remote -or $Path.StartsWith($m.Remote + '/', [StringComparison]::Ordinal)) {
            $rest = $Path.Substring($m.Remote.Length).TrimStart('/')
            $local = $m.Local
            if ($local -match '^[A-Za-z]:$') { $local += '\' }
            if (-not $rest) { return $local }
            return (Join-Path $local ($rest -replace '/', '\'))
        }
    }
    return $Path
}

function Get-HostOnlyPaths($Compose, [hashtable]$Vars, [string[]]$Services) {
    <# "service: path" for every volume of the given services (all, if none given) whose host folder only
       exists on a NAS or Linux box (/volume1/..., /share/..., /mnt/user/...). #>
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($s in $Compose.Services) {
        if ($Services -and $Services.Count -and $s.Name -notin $Services) { continue }
        foreach ($v in $s.Volumes) {
            $src = Resolve-ComposeText $v.Source $Vars
            if ($src -match $script:HostOnlyPathPattern) { $out.Add("$($s.Name): $src") }
        }
    }
    return @($out)
}

function Test-RecreateSafe {
    <# Whether recreating these services on the chosen Docker is safe. Refuses (Refuse = the reason) when
       Docker can't be asked, when none of them exist in the project on that Docker (recreating would make
       new copies there instead of changing yours), or when Docker on is this PC and the compose file uses
       NAS-only host folders. Missing lists the ones that would be made new. #>
    param([string]$Project, [string[]]$Services, $States, [string]$DockerOn, [string[]]$HostOnlyPaths)
    $label = Get-DockerLabel $DockerOn
    $r = [pscustomobject]@{ Refuse = ''; Missing = @() }
    $onThisPc = ([string]$DockerOn).Trim() -match '^$|^(default|desktop-linux|desktop-windows)$|^npipe://'
    if ($onThisPc -and @($HostOnlyPaths).Count) {
        $r.Refuse = "Nothing was recreated. Docker on is this PC ($(if (([string]$DockerOn).Trim()) { $DockerOn.Trim() } else { 'blank' })), but the compose file uses folders that only exist on your NAS ($(@($HostOnlyPaths)[0])$(if (@($HostOnlyPaths).Count -gt 1) { " and $(@($HostOnlyPaths).Count - 1) more" })). Recreating here would make new, broken copies of your apps on this PC. In Settings, set Docker on to your NAS (such as ssh://user@nas:22)."
        return $r
    }
    if ($null -eq $States) { $r.Refuse = "Nothing was recreated: $label couldn't be asked which containers it runs. Check Settings > Docker on (Test)."; return $r }
    $missing = @($Services | Where-Object { -not $States.ContainsKey($_) })
    $r.Missing = $missing
    if ($missing.Count -eq @($Services).Count) {
        $r.Refuse = "Nothing was recreated: $label has no containers in the project ""$Project"" for $(if ($missing.Count -eq 1) { $missing[0] } else { 'these apps' }). Recreating would make new copies there instead of changing the ones you run. Check Settings > Docker on and the project name."
    }
    return $r
}

function Invoke-Docker {
    <# Runs docker with the given arguments and a time limit, on the Docker that Settings > Docker on names
       (or -DockerOn). Returns @{ Code; Out; Err }. #>
    param([string[]]$Arguments, [int]$TimeoutSec = 20, [string]$DockerOn = $script:DockerHost)
    $exe = (Get-Command docker -ErrorAction SilentlyContinue).Source
    if (-not $exe) { return [pscustomobject]@{ Code = -1; Out = ''; Err = "Docker isn't installed on this PC (no docker command)." } }
    $hostArgs = @(Get-DockerHostArgs $DockerOn)
    if ($hostArgs.Count -and $TimeoutSec -lt 45) { $TimeoutSec = 45 }   # SSH takes a moment to connect
    $Arguments = @($hostArgs + $Arguments)
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = ($Arguments | ForEach-Object { if ($_ -match '[\s"]' -or $_ -eq '') { '"' + ($_ -replace '(\\*)"', '$1$1\"') + '"' } else { $_ } }) -join ' '
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch { Write-AppLog "Couldn't stop docker: $($_.Exception.Message)" }
        return [pscustomobject]@{ Code = -2; Out = ''; Err = "Docker didn't answer within $TimeoutSec seconds. Is Docker running?" }
    }
    return [pscustomobject]@{ Code = $p.ExitCode; Out = $o.Result; Err = $e.Result }
}

function Get-LongPath([string]$Path) {
    <# Full path with short 8.3 names (like PROGRA~1) turned into their long names, so two spellings of one file compare equal. #>
    $full = [IO.Path]::GetFullPath($Path)
    if (-not ('Ctp.LongPath' -as [type])) {
        Add-Type -Namespace Ctp -Name LongPath -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern uint GetLongPathName(string s, System.Text.StringBuilder l, uint n);'
    }
    $sb = New-Object System.Text.StringBuilder 1024
    if ([Ctp.LongPath]::GetLongPathName($full, $sb, 1024) -gt 0) { return $sb.ToString() }
    return $full
}

function Get-ComposeProject([string]$ComposePath) {
    <# The compose project that is running from this file (docker compose ls), or ''. #>
    return (Find-ComposeProject $ComposePath).Name
}

function Find-ComposeProject {
    <# The compose project running from this file on the chosen Docker: Name, and RemoteFile (the file's path
       on the Docker machine, such as /volume1/homes/me/docker-compose.yml) when Docker is elsewhere and the
       file is matched by its name. Error says why nothing was found. #>
    param([string]$ComposePath, [string]$DockerOn = $script:DockerHost)
    $res = [pscustomobject]@{ Name = ''; RemoteFile = ''; Error = '' }
    $r = Invoke-Docker @('compose', 'ls', '--all', '--format', 'json') -DockerOn $DockerOn
    if ($r.Code -ne 0) { $res.Error = ([string]$r.Err).Trim(); return $res }
    if (-not $r.Out.Trim()) { return $res }
    $list = ConvertFrom-Json $r.Out    # PowerShell 5.1 gives a JSON array back as one object: unroll it below
    return (Select-ComposeProject @($list) $ComposePath $DockerOn)
}

function Select-ComposeProject($List, [string]$ComposePath, [string]$DockerOn) {
    <# Find-ComposeProject's choice from docker compose ls's list (Name, ConfigFiles). A Windows path must be
       this file; on another machine the file is matched by its name. One project can list the same file
       twice (Synology: /var/services/homes/me/... and /volume1/homes/me/...): the /volume one is kept. #>
    $res = [pscustomobject]@{ Name = ''; RemoteFile = ''; Error = '' }
    $want = Get-LongPath $ComposePath
    $leaf = Split-Path -Leaf $ComposePath
    $byName = @()
    foreach ($p in @($List)) {
        if (-not $p) { continue }
        foreach ($f in ([string]$p.ConfigFiles -split ',')) {
            $f = $f.Trim()
            if ($f -match '^[A-Za-z]:\\|^\\\\') {
                try { if ((Get-LongPath $f) -ieq $want) { $res.Name = [string]$p.Name; return $res } } catch { Write-Verbose "Not a path: $f" }
            } elseif ($f.StartsWith('/') -and ($f -split '/')[-1] -ieq $leaf) { $byName += [pscustomobject]@{ Name = [string]$p.Name; File = $f } }
        }
    }
    $names = @($byName | ForEach-Object { $_.Name } | Select-Object -Unique)
    if (([string]$DockerOn).Trim() -and $names.Count -eq 1) {
        $pick = @($byName | Sort-Object { if ($_.File -match $script:HostOnlyPathPattern) { 0 } else { 1 } })[0]
        $res.Name = $pick.Name; $res.RemoteFile = $pick.File
    }
    elseif ($names.Count -gt 1) { $res.Error = "More than one project there uses a file called ${leaf}: $($names -join ', '). Type the project's name." }
    return $res
}

function ConvertTo-HostPath([string]$Path, $Maps) {
    <# The other way from Convert-HostPath: a path on this PC (J:\docker-compose.yml) as the Docker machine
       sees it (/volume1/homes/me/docker-compose.yml), or '' when no mapping covers it. #>
    if (-not $Path) { return '' }
    $full = $Path.TrimEnd('\')
    foreach ($m in @($Maps | Sort-Object { $_.Local.Length } -Descending)) {
        if (-not $m -or -not $m.Remote -or -not $m.Local) { continue }
        $loc = $m.Local.TrimEnd('\')
        if ($full -ieq $loc) { return $m.Remote }
        if ($full.StartsWith($loc + '\', [StringComparison]::OrdinalIgnoreCase)) { return $m.Remote + '/' + ($full.Substring($loc.Length + 1) -replace '\\', '/') }
    }
    return ''
}

function Get-SshTarget([string]$DockerOn) {
    <# User, Host and Port from ssh://user@host:port, or $null when Docker on isn't an ssh:// address. #>
    $m = [regex]::Match(([string]$DockerOn).Trim(), '^ssh://(?:([^@/]+)@)?([^:/]+)(?::(\d+))?/?$')
    if (-not $m.Success) { return $null }
    return [pscustomobject]@{ User = $m.Groups[1].Value; Host = $m.Groups[2].Value; Port = $m.Groups[3].Value }
}

function ConvertTo-ShellWord([string]$Text) {
    <# One word for the Linux shell on the NAS: 'single quoted', with ' inside written as '\''. #>
    return "'" + ($Text -replace "'", "'\''") + "'"
}

function Get-RecreateCommand {
    <# How to recreate the services: Exe and Args to run, Display (the command in words) and Error.
       With Docker on the NAS over SSH, docker compose runs ON the NAS (ssh ... docker compose ...), with the
       NAS's own paths for the compose and .env files: compose reads env_file and other files itself, and on
       this PC those NAS paths (/volume1/...) don't exist. NAS paths in Settings says where they are. #>
    param([string]$Project, [string]$ComposePath, [string]$EnvPath, [string[]]$Services, [string]$DockerOn = $script:DockerHost, $Maps)
    $res = [pscustomobject]@{ Exe = 'docker'; Args = @(); Display = ''; Error = '' }
    $ssh = Get-SshTarget $DockerOn
    if (-not $ssh) {
        $res.Args = @(Get-RecreateArguments $Project $ComposePath $EnvPath $Services $DockerOn)
        $res.Display = 'docker ' + (($res.Args | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' ')
        return $res
    }
    $rc = ConvertTo-HostPath $ComposePath $Maps
    if (-not $rc) { $res.Error = "Nothing was recreated: Settings > NAS paths doesn't say where $ComposePath is on the NAS (such as /volume1/homes/me = $(Split-Path -Parent $ComposePath)). docker compose has to run on the NAS with the NAS's own paths."; return $res }
    $words = @('docker', 'compose')
    if ($Project) { $words += @('-p', (ConvertTo-ShellWord $Project)) }
    $words += @('-f', (ConvertTo-ShellWord $rc))
    if ($EnvPath -and (Test-Path -LiteralPath $EnvPath -PathType Leaf)) {
        $re = ConvertTo-HostPath $EnvPath $Maps
        if (-not $re) { $res.Error = "Nothing was recreated: Settings > NAS paths doesn't say where $EnvPath is on the NAS."; return $res }
        $words += @('--env-file', (ConvertTo-ShellWord $re))
    }
    $words += @('up', '-d', '--no-deps', '--force-recreate') + @($Services | ForEach-Object { ConvertTo-ShellWord $_ })
    $remote = $words -join ' '
    $a = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15')
    if ($ssh.Port) { $a += @('-p', $ssh.Port) }
    if ($ssh.User) { $a += @('-l', $ssh.User) }
    $res.Exe = 'ssh'
    $res.Args = @($a + @($ssh.Host, '--', $remote))
    $res.Display = "ssh $(if ($ssh.Port) { "-p $($ssh.Port) " })$(if ($ssh.User) { "$($ssh.User)@" })$($ssh.Host) $remote"
    return $res
}

function Get-ContainerStates([string]$Project) {
    <# service -> state (running, exited ...) for a compose project, or $null when Docker can't be asked. #>
    if (-not $Project) { return $null }
    if ($script:DemoMode) { return @{ radarr = 'running'; sonarr = 'running'; prowlarr = 'running'; lidarr = 'running'; sabnzbd = 'running'; tautulli = 'exited'; whoami = 'running' } }
    $r = Invoke-Docker @('ps', '-a', '--filter', "label=com.docker.compose.project=$Project", '--format', '{{.Label "com.docker.compose.service"}}|{{.State}}')
    if ($r.Code -ne 0) { Write-AppLog "docker ps: $($r.Err.Trim())"; return $null }
    $states = @{}
    foreach ($l in ($r.Out -split "`r?`n")) { if ($l -match '^([^|]+)\|(.*)$') { $states[$Matches[1]] = $Matches[2].Trim() } }
    return $states
}

function Assert-SafeProject([string]$Project) {
    <# Test mode: only recreate throwaway test projects (named ctp-test...). #>
    if ($script:TestMode -and -not $script:DemoMode -and $Project -notlike 'ctp-test*') { throw "Test mode: refusing to recreate anything in the project ""$Project""." }
}

function Get-RecreateArguments([string]$Project, [string]$ComposePath, [string]$EnvPath, [string[]]$Services, [string]$DockerOn = $script:DockerHost) {
    <# docker's arguments for recreating the services. The compose and .env files are read on this PC; with
       Docker on another machine (-H ssh://...), the containers and their host folders are on that machine. #>
    $a = @(Get-DockerHostArgs $DockerOn) + @('compose')
    if ($Project) { $a += @('-p', $Project) }
    $a += @('-f', $ComposePath)
    if ($EnvPath -and (Test-Path -LiteralPath $EnvPath -PathType Leaf)) { $a += @('--env-file', $EnvPath) }
    $a += @('up', '-d', '--no-deps', '--force-recreate')
    return @($a + $Services)
}
#endregion ENGINE

# ---------------------------------------------------------------------------
#  Small helpers and settings
# ---------------------------------------------------------------------------
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$script:Dot = [string][char]0x00B7

# ---------------------------------------------------------------------------
#  Settings (stored in settings.json; the Jellyfin key encrypted with DPAPI)
# ---------------------------------------------------------------------------
Add-Type -AssemblyName System.Security
function Protect-Secret([string]$Text) {
    if (-not $Text) { return '' }
    $b = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Text), $null, 'CurrentUser')
    return [Convert]::ToBase64String($b)
}
function Unprotect-Secret([string]$Text) {
    if (-not $Text) { return '' }
    try { return [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($Text), $null, 'CurrentUser')) }
    catch { Write-AppLog "The saved Jellyfin key couldn't be read (made by another Windows account?)"; return '' }
}

function Get-AppSetting {
    $s = [ordered]@{ Look = 'System'; ComposeFile = ''; EnvFile = ''; Project = ''; DockerHost = ''; PathMap = ''; JellyfinUrl = ''; JellyfinKey = ''; Unticked = @(); Window = '' }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                if ($p.Name -eq 'Unticked') { $s.Unticked = @($p.Value | Where-Object { $_ } | ForEach-Object { [string]$_ }) } else { $s[$p.Name] = [string]$p.Value }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { [IO.File]::WriteAllText($script:SettingsPath, (ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 4), (New-Object Text.UTF8Encoding($false))) }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-EnvPath {
    <# The .env file: the one in Settings, or the .env beside the compose file. #>
    if ($script:Settings.EnvFile) { return $script:Settings.EnvFile }
    if ($script:Settings.ComposeFile) { return (Join-Path (Split-Path -Parent $script:Settings.ComposeFile) '.env') }
    return ''
}

$script:Settings = Get-AppSetting
$script:DockerHost = $script:Settings.DockerHost

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows, the default), used from the next start.
#  The colour is $script:AccentColour at the top; there is no colour setting.
# ---------------------------------------------------------------------------
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'Light' { return $false }
        default {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }   # no Windows look setting to read: use the light look
        }
    }
}
$script:Dark = Test-DarkLook
if ($env:CTP_LOOK -eq 'Dark') { $script:Dark = $true } elseif ($env:CTP_LOOK -eq 'Light') { $script:Dark = $false }   # only for tests and screenshots
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = '#EE9A73'; Select = (Get-Mix $script:AccentColour '#15110F' 0.42); Hover = (Get-Mix $script:AccentColour '#15110F' 0.16); Band = (Get-Mix $script:AccentColour '#15110F' 0.08) }
} else {
    @{ Accent = $script:FillColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.22); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.08); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.05) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#15110F'; Card = '#1F1915'; Line = '#3A2F29'; ScrollThumb = '#3A2F29'; Ink = '#F4EEEA'; Soft = '#C9BBB2'; AccentInk = '#FFFFFF'
       Field = '#110D0B'; Good = '#6CC48F'; Warn = '#E8B04E'; Bad = '#F07178'; Ring = '#93857C' }
} else {
    @{ Page = '#F6F1EE'; Card = '#FFFFFF'; Line = '#E6D8D0'; ScrollThumb = '#8C7F78'; Ink = '#1E1612'; Soft = '#5C4D45'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1F7A4D'; Warn = '#9A5B00'; Bad = '#B3261E'; Ring = '#9C8D85' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:Palette['Fill'] = $script:FillColour   # buttons, ticks and bars: white text on it stays readable in both looks
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('CtpDwm' -as [type])) { Add-Type -Namespace '' -Name 'CtpDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][CtpDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Container-Theme-Picker.ico'

# Shared styles: rounded buttons, slim scroll bars (as the Home Launcher's), text boxes, tick boxes,
# round choice buttons, drop-downs, list rows, menus and progress bars.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Fill}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Fill}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="TabOff" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="16,7"/><Setter Property="Background" Value="Transparent"/><Setter Property="BorderBrush" Value="Transparent"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="6"/><Setter Property="Minimum" Value="0"/><Setter Property="Maximum" Value="100"/><Setter Property="Foreground" Value="{Fill}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" CornerRadius="3" Background="{Line}"/>
          <Border x:Name="PART_Indicator" CornerRadius="3" Background="{TemplateBinding Foreground}" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="PasswordBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="PasswordBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBox"><Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="Transparent"/><Setter Property="BorderThickness" Value="0"/></Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,6" CornerRadius="6" Margin="0,0,0,1"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Fill}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Ring}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="8,0,0,0" VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Fill}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="34"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="11,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
      <Style.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger></Style.Triggers>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="12.5"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Soft}"/><Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="IconText" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/><Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Margin" Value="0,1,8,0"/>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="760" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <ScrollViewer MaxHeight="520" VerticalScrollBarVisibility="Auto"><TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/></ScrollViewer>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText, [Windows.Window]$Owner = $script:Window)
    if (Get-Command Hide-HomePath -ErrorAction SilentlyContinue) { $Text = Hide-HomePath $Text }
    if ($script:TestMode -and $env:CTP_AUTO_ANSWER) { Write-AppLog "TEST message answered '$($env:CTP_AUTO_ANSWER)': $Text"; return ($env:CTP_AUTO_ANSWER -eq 'yes') }   # tests only
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgChoice = 'no'
    $yes.Add_Click({ $script:MsgChoice = 'yes'; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return ($script:MsgChoice -eq 'yes')
}
#endregion MESSAGES



#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="24" Width="760">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutWhat" TextWrapping="Wrap" Margin="0,10,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <TextBlock x:Name="AboutThanks" Margin="0,4,0,0" Foreground="{Soft}" TextWrapping="Wrap"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Container-Theme-Picker.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = "$script:Description."
    $w.FindName('AboutWhat').Text         = "Reads your docker compose file and its .env file, lists every app theme.park themes (linuxserver mods and hotio scripts) and Jellyfin, and shows every theme.park theme drawn in its own colours. Apply sets the theme for the apps you tick, backs up every file first, and recreates the containers when you say so. Undo last change puts it all back. The theme list, colours and hotio scripts come fresh from theme.park's GitHub repo."
    $w.FindName('AboutData').Text         = "Your settings (the Jellyfin API key is encrypted for your Windows account), the theme cache and the backups that Undo uses: $(Hide-HomePath $script:DataDir)`nNothing is sent anywhere except to theme.park's GitHub and website (to read themes) and the Jellyfin you set up."
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) $e.Handled = $true; Invoke-Safely { Start-Process $e.Uri.AbsoluteUri } })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  $script:Dot  MIT licence"
    $w.FindName('AboutThanks').Text       = 'The themes are theme.park''s (theme-park.dev, MIT licence); this tool is not made by or connected with theme.park.'
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Container Theme Picker sets the theme.park theme (theme-park.dev) of all your themed Docker apps in one go, and Jellyfin's too, after showing you what the theme looks like.
It reads your docker compose file and its .env file. Nothing changes until you click Apply and say yes, and every file is backed up first.
## First time
1. Click Settings. Browse to your docker compose file. The .env file is usually the one beside it; browse to another one if you start your stack with --env-file.
2. If your stack runs on a NAS or another machine, fill in Docker on (such as ssh://user@192.168.1.10:22) and click Test. See the Docker page.
3. Click Detect beside Project name to find the running compose project (or type it).
4. If you use Jellyfin, fill in its address and an API key (Jellyfin: Dashboard > API Keys > +), and click Test.
5. Click Save, then Close. Your apps are listed on the left.
## Pick and apply a theme
1. Tick the apps you want to change (all are ticked to start with).
2. Click a theme in the gallery. The big preview shows a made-up app page in it.
3. Click Apply. It says exactly which lines of which files will change, and asks first.
4. Then it asks to recreate the containers, so the new theme takes effect. Say yes to do it now.
## Try it without your own setup
Start the app with -Demo (powershell -File Container-Theme-Picker.ps1 -Demo). It uses a made-up compose file and .env in a temporary folder, a pretend Docker and a pretend Jellyfin. Nothing real is touched.

=== Your apps
## The list
- Every service in the compose file that theme.park themes is listed, with Jellyfin (custom CSS) as its own row at the bottom.
- App: the service's name, and the theme.park app it uses (for example radarr).
- Theme now: the theme it has now, worked out from the .env file. "own" means it has a theme of its own (THEME_<APP>). Hover to see the line from the compose file.
- How: linuxserver mod (DOCKER_MODS with theme.park:<app>), hotio script (the 98-themepark script mounted into the container), Theme setting only (a TP_THEME line and nothing else), or custom CSS (Jellyfin). Hover for more.
- How says "DOCKER_MODS twice" (in orange) when a service has the same environment line more than once. Docker uses only the last one, so the others are lost: join two DOCKER_MODS lines into one with | between the mods. Hover over it for more.
- Running: what the Docker in Settings > Docker on says (running, exited ...), "No container" when it has none for that app (it's in the compose file but not set up), or "Unknown" when Docker can't be asked. For Jellyfin: Reachable or Not reachable. Hover for more.
- Script: for hotio apps, whether the script file is the same as theme.park's newest one.
## Which apps are found
- A service with a TP_THEME line, or DOCKER_MODS containing theme.park:<app> (also when it's joined with | to other mods), or TP_HOTIO=true with a volume onto /etc/cont-init.d/98-themepark.
- ${VARIABLES} are filled in from the .env file the way docker compose does, including ${THEME_RADARR:-${THEME}}.
## The buttons under the list
- Select all and Unselect all: tick or untick every app.
- Own theme for this app: gives the app you've clicked (highlighted) the theme picked in the gallery, and only that app. See the Own theme page.
- Back to the shared theme: the clicked app follows the shared theme again.
- Update scripts: fetches theme.park's newest hotio script for every app whose Script says "Script update available", after backing up the old ones. It asks first.
- Recreate to get the latest: recreates the ticked apps so they pick up theme.park's newest files. It asks first.
- Read again (F5, at the top): reads the compose file, the .env and Docker again.

=== Themes
## The gallery
- Every theme.park theme is a card drawn from the theme's own colours: the page background, the panels, the menu, a button, the accent and the text.
- Click a card to pick it. The big preview below shows a made-up app page in that theme.
- Search finds themes by name. Clear (or Esc) empties the box. Ctrl+F goes to the box.
- Show: All, theme.park's own, Community themes, or New since the last check.
- A card says Community for theme.park's community themes, New for themes that weren't there at the last check, and In use for themes your apps use now.
## Always up to date
- theme.park adds and changes themes from time to time on its GitHub repo (themepark-dev/theme.park).
- Each time the app starts, and whenever you click Check for new themes, it fetches the current theme list and every theme's CSS (its colours) from that repo, falling back to theme-park.dev. Each look-up gives up after 15 seconds.
- The last good copy is kept, so the gallery still works when you're offline. The line above the gallery says when the themes were last checked and how many are new.
## Community themes
theme.park's community themes need TP_COMMUNITY_THEME=true in the container as well. When you pick one, Apply adds that line where it's missing (it's in the list of changes it shows you), and sets it back to false when you pick an ordinary theme again.
## Add-ons
Some apps have theme.park add-ons (such as a darker look, or a 4K logo). When you click an app that has some, they're listed beside the preview: tick the ones you want and click Save add-ons. They go in TP_ADDON, with | between them.

=== Apply
## One theme for all the ticked apps
- Your compose file's TP_THEME lines usually say TP_THEME=${THEME}, so Apply sets THEME= in the .env file (or whichever variable the lines use).
- An app that has a theme of its own (THEME_<APP>) gets its own variable set instead.
- An app whose theme is written in the compose file (TP_THEME=nord) has that line changed.
- If an app you didn't tick uses the same variable, the list of changes says so: it changes too when it's next recreated. Give it its own theme to keep its theme.
- Jellyfin, if it's ticked, gets the same theme (see the Jellyfin page).
## Before anything is written
- You see every change, line by line, and it asks first.
- Every file it changes is backed up in the history folder first (About says where).
## Recreating
- A theme change only takes effect when the container is recreated (a restart isn't enough, because the theme is in the container's settings).
- After Apply, it lists the containers and asks. Yes runs docker compose -p <project> -f <compose file> --env-file <.env> up -d --no-deps --force-recreate <apps>, and Docker's output is shown in the box at the bottom.
- Recreating stops each app for a moment while it's made again; your settings and data (its volumes) are kept.
- It runs on the Docker in Settings > Docker on. To keep you safe it refuses when that Docker doesn't run these apps in your project (recreating would make new copies there instead of changing yours), and when Docker on is this PC but the compose file uses NAS-only folders such as /volume1/...
## Master folders
- A folder with Env_* files (such as Env_Windows and Env_Linux) and no .env is a master folder: the templates you copy a .env from. A .env is never written there.
- When the .env would go in one, it says so and offers to change the THEME= line in every Env_* file instead (it asks first). Copy the right one to where you start your stack, then recreate.

=== Own theme
## A theme for one app
1. Click the app in the list (it's highlighted).
2. Click a theme in the gallery.
3. Click Own theme for this app, and say yes.
- Its TP_THEME line changes from ${THEME} to ${THEME_<APP>:-${THEME}}, and THEME_<APP>=<theme> is added to the .env file under THEME. So it keeps its own theme, and follows THEME again if you take THEME_<APP> out.
- It shows the exact lines and asks before changing the compose file.
## Back to the shared theme
Click the app, then Back to the shared theme. THEME_<APP> is taken out of the .env; the compose line stays as it is, and falls back to THEME.

=== Scripts
## hotio scripts
- hotio containers are themed by theme.park's 98-themepark script, mounted from a folder on your PC (often the folder a HOTIO variable in the .env points to).
- The Script column compares each one with the newest one in theme.park's GitHub repo: Script up to date, or Script update available (theme.park has a newer one: click Update scripts). Script file missing: there's no file where the compose file says. No script mounted: the app has no 98-themepark volume.
- Script folder unknown means the file's path (such as /volume1/docker/...) is on the NAS, and Settings > NAS paths doesn't say where that folder is on this PC. Add it (such as /volume1/homes/me = J:\) and the scripts are checked and updated through that drive.
## Update scripts
1. Click Update scripts. It lists the files it will replace and asks first.
2. The old files are backed up (Undo last change puts them back), and the newest ones are written exactly as theme.park has them (they're Linux scripts, so their line endings are kept).
3. Then it offers to recreate those apps, so they run the new script.
## linuxserver mods
linuxserver containers with the theme.park mod download theme.park's newest mod each time the container is created, so there's nothing to update on your PC. Recreate to get the latest recreates the ticked apps (it asks first).

=== Jellyfin
## Set it up
1. Settings > Jellyfin: the address, such as http://192.168.1.10:8096, and an API key (in Jellyfin: Dashboard > API Keys > +).
2. Click Test. It says whether Jellyfin answered and which theme its custom CSS uses now.
## What it changes
- Jellyfin's Dashboard > General > Custom CSS (Branding), through Jellyfin's own API.
- It writes two theme.park @import lines between two marker comments at the top of the CSS. Anything else in your custom CSS stays as it is; next time, only the lines between the markers are replaced. theme.park lines you wrote by hand are moved into the block.
- The old CSS is saved first, so Undo last change puts it back.
- Jellyfin needs no recreate: reload its page in the browser.

=== Undo
## Undo last change
1. Click Undo last change.
2. It says what it will put back and asks.
3. Every file the last change wrote is put back from its backup (a file it made is taken away), and Jellyfin's CSS too.
4. Then it offers to recreate the apps, so they go back to their old theme.
- Click it again to undo the change before that. The backups are kept in the history folder (About says where), one folder per change, named by its date and time.

=== More
## Keyboard
- F1: this Help
- F5: read again
- Ctrl+F: the theme search box. Esc in a box: clear it.
## Settings
- Compose file and .env file (Browse, Clear), Project name (Detect, Clear), Docker on (Test, Clear) and NAS paths (Clear), the Jellyfin address and API key (each with Clear, and Test), and the look (Light, Dark or the same as Windows, used from the next start).
- Save keeps Settings open; Close shuts it. Your apps are read again when it closes.
## Docker
- Every docker command (Running, Detect, Recreate) goes to the Docker in Settings > Docker on. Blank means this PC's Docker (Docker Desktop). For a NAS, type ssh://user@address:port (such as ssh://admin@192.168.1.10:22). A docker context's name works too.
- With a NAS over SSH, the list is read through your mapped drive (such as J:\), and Recreate runs docker compose on the NAS itself (ssh ... docker compose -f /volume1/.../docker-compose.yml ...), because compose reads env_file and other files with the NAS's own paths. NAS paths must say where the compose file's folder is on this PC.
- Docker isn't needed to change files: without it the Running column shows "?" and it can't recreate.
- Never Recreate a NAS stack with Docker on blank: it would make new copies of your apps on this PC. The tool refuses when it sees NAS folders such as /volume1/....
## NAS paths
- hotio scripts are mounted from a folder on the NAS (such as /volume1/homes/me/themes/hotio). Say where that folder is on this PC, such as /volume1/homes/me = J:\, so Script can check them and Update scripts can write them. Separate more than one with ;.
- Detect fills it in when Docker on is a NAS and NAS paths is blank (the folder the compose file is in there = the folder it's in here).
## Setting up SSH to a Synology NAS (once)
1. In DSM: Control Panel > Terminal & SNMP: tick Enable SSH service (note the port).
2. On this PC, make a key (PowerShell): ssh-keygen -t ed25519 -f $env:USERPROFILE\.ssh\id_ed25519_nas (press Enter twice for no passphrase).
3. Copy it to the NAS (asks for your NAS password once): type $env:USERPROFILE\.ssh\id_ed25519_nas.pub | ssh -p <port> <user>@<nas> "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys"
4. In %USERPROFILE%\.ssh\config add: Host <nas> / Port <port> / User <user> / IdentityFile ~/.ssh/id_ed25519_nas / IdentitiesOnly yes / BatchMode yes (each on its own line, the last five indented).
5. Let that user use Docker, on the NAS over SSH: sudo synogroup --add docker <user> (makes the group docker with that user), then sudo chown root:docker /var/run/docker.sock. If docker isn't found over SSH, also: sudo ln -s /usr/local/bin/docker /usr/bin/docker
6. Test: ssh <nas> docker ps should list your containers without asking for a password. Then Settings > Docker on: ssh://<user>@<nas>:<port>, and Test.
- Synology can put the socket back to root only after an update or a restart of Container Manager: run step 5's chown again if Test says permission denied.
## Where things are kept
- Settings: %APPDATA%\Container Theme Picker\settings.json (the Jellyfin key encrypted for your Windows account).
- The theme cache: %APPDATA%\Container Theme Picker\cache. The backups: %APPDATA%\Container Theme Picker\history.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as Jellyfin. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1300" Height="1040" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    if ($script:TestHelpHook) { & $script:TestHelpHook $w $state }   # tests only
    [void]$w.ShowDialog()
}

function Get-BoxPath([string]$Text) {
    <# A path typed in Settings: quotes and spaces trimmed, %VARIABLES% (like %USERPROFILE%) filled in. #>
    return [Environment]::ExpandEnvironmentVariables($Text.Trim('"', ' '))
}

function Show-Settings {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1010" SizeToContent="Height" MinWidth="850" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="22,10,22,16">
    <DockPanel DockPanel.Dock="Bottom" Margin="0,18,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True" ToolTip="Save the settings (Settings stays open)"/>
        <Button x:Name="BtnClose" Content="Close" MinWidth="84" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="TxtSaved" Foreground="{Good}" VerticalAlignment="Center" TextWrapping="Wrap"/>
    </DockPanel>
    <StackPanel Grid.IsSharedSizeScope="True">
      <TextBlock Text="Your stack" Style="{StaticResource Section}"/>
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="140"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto" SharedSizeGroup="SetBtn"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
        <TextBlock Text="Compose file" VerticalAlignment="Center"/>
        <Grid Grid.Column="1" Margin="0,4"><TextBox x:Name="TxtCompose" Height="34"/><TextBlock x:Name="HintCompose" Text="Your docker-compose.yml (or compose.yaml)" Foreground="{Soft}" Margin="10,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/></Grid>
        <Button x:Name="BtnBrowseCompose" Grid.Column="2" Content="Browse..." Style="{StaticResource Small}" Margin="8,4,0,4"/>
        <Button x:Name="ClrCompose" Grid.Column="3" Content="Clear" Style="{StaticResource Small}" Margin="6,4,0,4"/>
        <TextBlock Grid.Row="1" Text=".env file" VerticalAlignment="Center"/>
        <Grid Grid.Row="1" Grid.Column="1" Margin="0,4"><TextBox x:Name="TxtEnv" Height="34"/><TextBlock x:Name="HintEnv" Text="Blank: the .env beside the compose file" Foreground="{Soft}" Margin="10,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/></Grid>
        <Button x:Name="BtnBrowseEnv" Grid.Row="1" Grid.Column="2" Content="Browse..." Style="{StaticResource Small}" Margin="8,4,0,4"/>
        <Button x:Name="ClrEnv" Grid.Row="1" Grid.Column="3" Content="Clear" Style="{StaticResource Small}" Margin="6,4,0,4"/>
        <TextBlock Grid.Row="2" Text="Project name" VerticalAlignment="Center"/>
        <Grid Grid.Row="2" Grid.Column="1" Margin="0,4"><TextBox x:Name="TxtProject" Height="34"/><TextBlock x:Name="HintProject" Text="The compose project's name (docker compose ls)" Foreground="{Soft}" Margin="10,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/></Grid>
        <Button x:Name="BtnDetect" Grid.Row="2" Grid.Column="2" Content="Detect" Style="{StaticResource Small}" Margin="8,4,0,4" ToolTip="Ask Docker which running project uses this compose file"/>
        <Button x:Name="ClrProject" Grid.Row="2" Grid.Column="3" Content="Clear" Style="{StaticResource Small}" Margin="6,4,0,4"/>
        <TextBlock x:Name="TxtStackNote" Grid.Row="3" Grid.Column="1" Grid.ColumnSpan="3" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,4,0,0"/>
      </Grid>
      <TextBlock Text="Docker" Style="{StaticResource Section}"/>
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="140"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto" SharedSizeGroup="SetBtn"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
        <TextBlock Text="Docker on" VerticalAlignment="Center"/>
        <Grid Grid.Column="1" Margin="0,4"><TextBox x:Name="TxtDocker" Height="34"/><TextBlock x:Name="HintDocker" Text="Blank: this PC. A NAS: ssh://user@192.168.1.10:22. Or a docker context's name" Foreground="{Soft}" Margin="10,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/></Grid>
        <Button x:Name="BtnTestDocker" Grid.Column="2" Content="Test" Style="{StaticResource Small}" Margin="8,4,0,4" ToolTip="Ask that Docker for its version and which projects it runs (reads only)"/>
        <Button x:Name="ClrDocker" Grid.Column="3" Content="Clear" Style="{StaticResource Small}" Margin="6,4,0,4"/>
        <TextBlock Grid.Row="1" Text="NAS paths" VerticalAlignment="Center"/>
        <Grid Grid.Row="1" Grid.Column="1" Margin="0,4"><TextBox x:Name="TxtPathMap" Height="34"/><TextBlock x:Name="HintPathMap" Text="Where NAS folders are on this PC, such as /volume1/homes/me = J:\ (more: separate with ;)" Foreground="{Soft}" Margin="10,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/></Grid>
        <Button x:Name="ClrPathMap" Grid.Row="1" Grid.Column="3" Content="Clear" Style="{StaticResource Small}" Margin="6,4,0,4"/>
        <TextBlock x:Name="TxtDockerNote" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="3" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,4,0,0" Text="Recreate, Running and Detect use this Docker. Blank uses this PC's Docker (Docker Desktop)."/>
      </Grid>
      <TextBlock Text="Jellyfin (optional)" Style="{StaticResource Section}"/>
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="140"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
        <TextBlock Text="Address" VerticalAlignment="Center"/>
        <Grid Grid.Column="1" Margin="0,4"><TextBox x:Name="TxtJfUrl" Height="34"/><TextBlock x:Name="HintJfUrl" Text="such as http://192.168.1.10:8096" Foreground="{Soft}" Margin="10,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/></Grid>
        <Button x:Name="ClrJfUrl" Grid.Column="2" Content="Clear" Style="{StaticResource Small}" Margin="8,4,0,4"/>
        <TextBlock Grid.Row="1" Text="API key" VerticalAlignment="Center"/>
        <PasswordBox x:Name="PwdJfKey" Grid.Row="1" Grid.Column="1" Height="34" Margin="0,4"/>
        <Button x:Name="ClrJfKey" Grid.Row="1" Grid.Column="2" Content="Clear" Style="{StaticResource Small}" Margin="8,4,0,4"/>
        <DockPanel Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,6,0,0">
          <Button x:Name="BtnTestJf" DockPanel.Dock="Left" Content="Test" Style="{StaticResource Small}" VerticalAlignment="Top" ToolTip="Ask Jellyfin for its custom CSS (reads only)"/>
          <TextBlock x:Name="TxtTestJf" FontSize="12.5" TextWrapping="Wrap" Margin="6,4,0,0" Text="In Jellyfin: Dashboard > API Keys > +. Test only reads."/>
        </DockPanel>
      </Grid>
      <TextBlock Text="Look" Style="{StaticResource Section}"/>
      <StackPanel Orientation="Horizontal">
        <RadioButton x:Name="RbSystem" Content="Same as Windows" GroupName="Look" Margin="0,8,24,0"/>
        <RadioButton x:Name="RbLight" Content="Light" GroupName="Look" Margin="0,8,24,0"/>
        <RadioButton x:Name="RbDark" Content="Dark" GroupName="Look"/>
      </StackPanel>
      <TextBlock Text="Used from the next start." Foreground="{Soft}" FontSize="12.5" Margin="0,6,0,0"/>
    </StackPanel>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $script:Window
    $w.Title = "Settings - $script:AppName"
    $f = @{ Window = $w; Dirty = $false }
    foreach ($n in 'TxtCompose', 'HintCompose', 'BtnBrowseCompose', 'ClrCompose', 'TxtEnv', 'HintEnv', 'BtnBrowseEnv', 'ClrEnv', 'TxtProject', 'HintProject', 'BtnDetect', 'ClrProject', 'TxtStackNote',
                   'TxtDocker', 'HintDocker', 'BtnTestDocker', 'ClrDocker', 'TxtPathMap', 'HintPathMap', 'ClrPathMap', 'TxtDockerNote',
                   'TxtJfUrl', 'HintJfUrl', 'ClrJfUrl', 'PwdJfKey', 'ClrJfKey', 'BtnTestJf', 'TxtTestJf', 'RbSystem', 'RbLight', 'RbDark', 'BtnSave', 'BtnClose', 'TxtSaved') { $f[$n] = $w.FindName($n) }
    $f.TxtCompose.Text = Hide-HomePath $script:Settings.ComposeFile; $f.TxtEnv.Text = Hide-HomePath $script:Settings.EnvFile; $f.TxtProject.Text = $script:Settings.Project
    $f.TxtDocker.Text = $script:Settings.DockerHost; $f.TxtPathMap.Text = $script:Settings.PathMap
    $f.TxtJfUrl.Text = $script:Settings.JellyfinUrl; $f.PwdJfKey.Password = Unprotect-Secret $script:Settings.JellyfinKey
    switch ($script:Settings.Look) { 'Light' { $f.RbLight.IsChecked = $true } 'Dark' { $f.RbDark.IsChecked = $true } default { $f.RbSystem.IsChecked = $true } }
    $f.Refresh = {
        foreach ($p in @(@('TxtCompose', 'HintCompose', 'ClrCompose'), @('TxtEnv', 'HintEnv', 'ClrEnv'), @('TxtProject', 'HintProject', 'ClrProject'), @('TxtDocker', 'HintDocker', 'ClrDocker'), @('TxtPathMap', 'HintPathMap', 'ClrPathMap'), @('TxtJfUrl', 'HintJfUrl', 'ClrJfUrl'))) {
            $has = [bool]$f[$p[0]].Text
            $f[$p[1]].Visibility = if ($has) { 'Collapsed' } else { 'Visible' }
            $f[$p[2]].IsEnabled = $has
        }
        $f.ClrJfKey.IsEnabled = [bool]$f.PwdJfKey.Password
        $note = ''
        $cp = (Get-BoxPath $f.TxtCompose.Text)
        if ($cp) {
            if (-not (Test-Path -LiteralPath $cp -PathType Leaf)) { $note = "There's no file at that address." }
            else {
                $ep = if ($f.TxtEnv.Text) { (Get-BoxPath $f.TxtEnv.Text) } else { Join-Path (Split-Path -Parent $cp) '.env' }
                if (Test-Path -LiteralPath $ep -PathType Leaf) { $note = "Variables from $ep." }
                elseif (Test-MasterFolder (Split-Path -Parent $ep)) { $note = "$(Split-Path -Parent $ep) has Env_* templates and no .env: a master folder. A .env is never written there; Apply offers to change the Env_* files instead. Browse to the .env you start your stack with, if it's somewhere else." }
                else { $note = "There's no .env at $ep yet; Apply makes one (asking first)." }
            }
        }
        $f.TxtStackNote.Text = $note
    }
    & $f.Refresh
    foreach ($n in 'TxtCompose', 'TxtEnv', 'TxtProject', 'TxtDocker', 'TxtPathMap', 'TxtJfUrl') {
        $f[$n].Add_TextChanged({ & $f.Refresh })
        $f[$n].Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape' -and $s.Text) { $s.Clear(); $e.Handled = $true } })
    }
    $f.PwdJfKey.Add_PasswordChanged({ & $f.Refresh })
    $f.PwdJfKey.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape' -and $s.Password) { $s.Clear(); $e.Handled = $true } })
    $f.ClrCompose.Add_Click({ $f.TxtCompose.Clear(); [void]$f.TxtCompose.Focus() })
    $f.ClrEnv.Add_Click({ $f.TxtEnv.Clear(); [void]$f.TxtEnv.Focus() })
    $f.ClrProject.Add_Click({ $f.TxtProject.Clear(); [void]$f.TxtProject.Focus() })
    $f.ClrDocker.Add_Click({ $f.TxtDocker.Clear(); [void]$f.TxtDocker.Focus() })
    $f.ClrPathMap.Add_Click({ $f.TxtPathMap.Clear(); [void]$f.TxtPathMap.Focus() })
    $f.BtnTestDocker.Add_Click({
            Invoke-Safely {
                $d = $f.TxtDocker.Text.Trim()
                $label = Get-DockerLabel $d
                if ($script:DemoMode) { $f.TxtDockerNote.Text = "$label answered (the demo's pretend Docker)."; $f.TxtDockerNote.Foreground = Get-Brush 'Good'; return }
                $w.Cursor = 'Wait'
                try {
                    $r = Invoke-Docker @('version', '--format', '{{.Server.Version}}') -DockerOn $d
                    if ($r.Code -ne 0) {
                        $err = (([string]$r.Err).Trim() -split "`r?`n" | Where-Object { $_ } | Select-Object -First 2) -join ' '
                        if ($err -match 'Host key verification failed') { $err = "This PC doesn't know the NAS's SSH key yet: run ssh once in a terminal (Help > More says how), then Test again." }
                        elseif ($err -match 'Permission denied \(publickey') { $err = "The NAS didn't accept this PC's SSH key. Add it to the NAS (Help > More)." }
                        elseif ($err -match 'docker: (command )?not found|dial-stdio') { $err = "SSH works, but the NAS can't run docker for this user. Help > More says how to allow it. ($err)" }
                        elseif ($err -match 'permission denied while trying to connect') { $err = "SSH works, but this user may not use Docker on the NAS. Help > More says how to allow it." }
                        $f.TxtDockerNote.Text = "$label didn't answer: $err"; $f.TxtDockerNote.Foreground = Get-Brush 'Bad'; return
                    }
                    $ver = ([string]$r.Out).Trim()
                    $cp = Get-BoxPath $f.TxtCompose.Text
                    $found = if ($cp) { Find-ComposeProject $cp -DockerOn $d } else { $null }
                    $extra = if ($found -and $found.Name) { " It runs this compose file as the project ""$($found.Name)""$(if ($found.RemoteFile) { " ($($found.RemoteFile) there)" })." } elseif ($cp) { ' It runs nothing from this compose file.' } else { '' }
                    $f.TxtDockerNote.Text = "$label answered: Docker $ver.$extra"; $f.TxtDockerNote.Foreground = Get-Brush 'Good'
                } finally { $w.Cursor = $null }
            }
        })
    $f.ClrJfUrl.Add_Click({ $f.TxtJfUrl.Clear(); [void]$f.TxtJfUrl.Focus() })
    $f.ClrJfKey.Add_Click({ $f.PwdJfKey.Clear(); [void]$f.PwdJfKey.Focus() })
    $f.BtnBrowseCompose.Add_Click({
            Invoke-Safely {
                $p = Select-OpenFile -Title 'Your docker compose file' -Filter 'Compose files (*.yml;*.yaml)|*.yml;*.yaml|All files (*.*)|*.*' -Start (Get-BoxPath $f.TxtCompose.Text)
                if ($p) { $f.TxtCompose.Text = $p }
            }
        })
    $f.BtnBrowseEnv.Add_Click({
            Invoke-Safely {
                $start = if ($f.TxtEnv.Text) { Get-BoxPath $f.TxtEnv.Text } elseif ($f.TxtCompose.Text) { Join-Path (Split-Path -Parent (Get-BoxPath $f.TxtCompose.Text)) '.env' } else { '' }
                $p = Select-OpenFile -Title 'The .env file your stack starts with' -Filter 'Environment files (.env;*.env)|.env;*.env|All files (*.*)|*.*' -Start $start
                if ($p) { $f.TxtEnv.Text = $p }
            }
        })
    $f.BtnDetect.Add_Click({
            Invoke-Safely {
                $cp = (Get-BoxPath $f.TxtCompose.Text)
                if (-not $cp) { $f.TxtStackNote.Text = 'Pick the compose file first.'; return }
                $w.Cursor = 'Wait'
                $d = $f.TxtDocker.Text.Trim()
                try { $found = if ($script:DemoMode) { [pscustomobject]@{ Name = 'demo-stack'; RemoteFile = ''; Error = '' } } else { Find-ComposeProject $cp -DockerOn $d } } finally { $w.Cursor = $null }
                $p = $found.Name
                if ($p) {
                    $f.TxtProject.Text = $p
                    $f.TxtStackNote.Text = "$(Get-DockerLabel $d) runs this file as the project ""$p""$(if ($found.RemoteFile) { " (it's $($found.RemoteFile) there)" })."
                    # Docker elsewhere: the folder the compose file is in there is the folder it's in here.
                    if ($found.RemoteFile -and -not $f.TxtPathMap.Text.Trim()) {
                        $remoteDir = $found.RemoteFile.Substring(0, $found.RemoteFile.LastIndexOf('/'))
                        $localDir = Split-Path -Parent $cp
                        if ($remoteDir) { $f.TxtPathMap.Text = "$remoteDir = $localDir"; $f.TxtStackNote.Text += " NAS paths filled in from it: $remoteDir = $localDir." }
                    }
                }
                elseif ($found.Error) { $f.TxtStackNote.Text = "$(Get-DockerLabel $d) didn't answer: $($found.Error)" }
                else { $f.TxtStackNote.Text = "$(Get-DockerLabel $d) isn't running anything from this file$(if (-not $d) { ' (or Docker isn''t running). If your stack runs on a NAS, set Docker on below first' }). Type the project's name if you know it: it's the name in docker compose ls, usually the folder's name." }
            }
        })
    $f.BtnTestJf.Add_Click({
            Invoke-Safely {
                $u = $f.TxtJfUrl.Text.Trim(); $k = $f.PwdJfKey.Password
                if (-not $u -or -not $k) { $f.TxtTestJf.Text = 'Fill in the address and API key first.'; $f.TxtTestJf.Foreground = Get-Brush 'Warn'; return }
                $w.Cursor = 'Wait'
                try {
                    $b = Get-JellyfinBranding $u $k
                    $t = Get-CssTheme ([string]$b.CustomCss)
                    $f.TxtTestJf.Text = "Jellyfin answered. Its custom CSS $(if ($t.Theme) { "uses theme.park's $($t.Theme) theme" } elseif ([string]$b.CustomCss) { "has no theme.park theme yet (it has CSS of its own, which will be kept)" } else { 'is empty' })."
                    $f.TxtTestJf.Foreground = Get-Brush 'Good'
                } catch {
                    $msg = $_.Exception.Message
                    if ($msg -match '401|403') { $msg = "Jellyfin said no: the API key isn't right." }
                    $f.TxtTestJf.Text = "Jellyfin didn't answer: $msg"; $f.TxtTestJf.Foreground = Get-Brush 'Bad'
                } finally { $w.Cursor = $null }
            }
        })
    $f.BtnSave.Add_Click({
            Invoke-Safely {
                $script:Settings.ComposeFile = (Get-BoxPath $f.TxtCompose.Text)
                $script:Settings.EnvFile = (Get-BoxPath $f.TxtEnv.Text)
                $script:Settings.Project = $f.TxtProject.Text.Trim()
                $script:Settings.DockerHost = $f.TxtDocker.Text.Trim(); $script:DockerHost = $script:Settings.DockerHost
                $script:Settings.PathMap = $f.TxtPathMap.Text.Trim()
                $script:Settings.JellyfinUrl = $f.TxtJfUrl.Text.Trim().TrimEnd('/')
                $script:Settings.JellyfinKey = Protect-Secret $f.PwdJfKey.Password
                $script:Settings.Look = if ($f.RbLight.IsChecked) { 'Light' } elseif ($f.RbDark.IsChecked) { 'Dark' } else { 'System' }
                Save-AppSetting
                $f.Dirty = $true
                $f.TxtSaved.Text = "Saved at $((Get-Date).ToString('HH:mm:ss'))."
            }
        })
    $f.BtnClose.Add_Click({ $w.Close() })
    if ($script:TestSettingsHook) { & $script:TestSettingsHook $w $f }   # tests only
    [void]$w.ShowDialog()
    return $f.Dirty
}

function Select-OpenFile([string]$Title, [string]$Filter, [string]$Start) {
    $d = New-Object Microsoft.Win32.OpenFileDialog
    $d.Title = $Title; $d.Filter = $Filter; $d.CheckFileExists = $true
    if ($Start) {
        $dir = Split-Path -Parent $Start
        if ($dir -and (Test-Path -LiteralPath $dir -PathType Container)) { $d.InitialDirectory = $dir; $d.FileName = Split-Path -Leaf $Start }
    }
    if ($d.ShowDialog($script:Window)) { return $d.FileName }
    return ''
}

# ---------------------------------------------------------------------------
#  The demo: a made-up stack in a temporary folder, a pretend Docker and a pretend Jellyfin
# ---------------------------------------------------------------------------
function Initialize-Demo {
    $dir = Join-Path $script:DataDir 'stack'
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    if (Test-Path -LiteralPath $script:HistoryDir) { Get-ChildItem -LiteralPath $script:HistoryDir | Remove-Item -Recurse -Force }
    New-Item -ItemType Directory -Path (Join-Path $dir 'themes\hotio') -Force | Out-Null
    $compose = @'
# A made-up media stack for the Container Theme Picker demo.
services:
  radarr:
    image: ghcr.io/hotio/radarr
    container_name: radarr
    environment:
      - PUID=1000
      - PGID=1000
      - TP_HOTIO=true
      - TP_THEME=${THEME}
    volumes:
      - ./config/radarr:/config
      - ${HOTIO}/98-themepark-radarr:/etc/cont-init.d/98-themepark

  sonarr:
    image: ghcr.io/hotio/sonarr
    container_name: sonarr
    environment:
      - PUID=1000
      - TP_HOTIO=true
      - TP_THEME=${THEME_SONARR:-${THEME}}
      - TP_ADDON=sonarr-4k-logo
    volumes:
      - ./config/sonarr:/config
      - ${HOTIO}/98-themepark-sonarr:/etc/cont-init.d/98-themepark

  prowlarr:
    image: ghcr.io/hotio/prowlarr
    container_name: prowlarr
    environment:
      - TP_HOTIO=true
      - TP_THEME=${THEME}
    volumes:
      - ${HOTIO}/98-themepark-prowlarr:/etc/cont-init.d/98-themepark

  lidarr:
    image: lscr.io/linuxserver/lidarr:latest
    container_name: lidarr
    environment:
      - PUID=1000
      - DOCKER_MODS=linuxserver/mods:universal-ffmpeg|ghcr.io/themepark-dev/theme.park:lidarr
      - TP_THEME=${THEME}

  sabnzbd:
    image: lscr.io/linuxserver/sabnzbd:latest
    container_name: sabnzbd
    environment:
      - DOCKER_MODS=ghcr.io/themepark-dev/theme.park:sabnzbd
      - TP_THEME=${THEME}

  tautulli:
    image: lscr.io/linuxserver/tautulli:latest
    container_name: tautulli
    environment:
      - DOCKER_MODS=ghcr.io/themepark-dev/theme.park:tautulli
      - TP_THEME=${THEME}

  whoami:
    image: traefik/whoami
    container_name: whoami
'@
    $envText = @'
# Made-up settings for the demo stack.
PUID=1000
PGID=1000
HOTIO=./themes/hotio

# theme.park: the theme every app uses, unless it has a THEME_<APP> of its own.
THEME=nord
THEME_SONARR=dracula
'@
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $dir 'docker-compose.yml'), $compose.Replace("`r`n", "`n"), $utf8)
    [IO.File]::WriteAllText((Join-Path $dir '.env'), $envText.Replace("`r`n", "`n"), $utf8)
    foreach ($a in 'radarr', 'sonarr', 'prowlarr') {
        [IO.File]::WriteAllText((Join-Path $dir "themes\hotio\98-themepark-$a"), "#!/command/with-contenv bash`n# An older theme.park script (made up for the demo).`necho 'theme.park'`n", $utf8)
    }
    [IO.File]::WriteAllText((Join-Path $script:DataDir 'demo-jellyfin.css'), "/* My own tweaks */`n.skinHeader { opacity: 0.95; }`n", $utf8)
    $script:Settings.ComposeFile = Join-Path $dir 'docker-compose.yml'
    $script:Settings.EnvFile = ''
    $script:Settings.Project = 'demo-stack'
    $script:Settings.DockerHost = ''; $script:DockerHost = ''
    $script:Settings.PathMap = ''
    $script:Settings.JellyfinUrl = 'http://jellyfin.demo:8096'
    $script:Settings.JellyfinKey = Protect-Secret 'demo'
    $script:Settings.Unticked = @()
    Save-AppSetting
}

# ---------------------------------------------------------------------------
#  Rows of the app list (a small class, so tick boxes and columns update by themselves)
# ---------------------------------------------------------------------------
if (-not ('Ctp.AppRow' -as [type])) {
    Add-Type -ReferencedAssemblies PresentationCore, WindowsBase -TypeDefinition @'
using System.ComponentModel;
namespace Ctp {
    public class AppRow : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        void Set<T>(ref T field, T value, string name) { field = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(name)); }
        bool ticked; string name = "", app = "", theme = "", themeTip = "", how = "", howTone = "Soft", running = "", runTone = "Soft", script = "", scriptTone = "Soft", scriptTip = "";
        object swatch;
        string howTip, runTip;   // null: no tooltip (an empty one would show as a little empty box)
        public bool Ticked { get { return ticked; } set { Set(ref ticked, value, "Ticked"); } }
        public string Name { get { return name; } set { Set(ref name, value, "Name"); } }
        public string App { get { return app; } set { Set(ref app, value, "App"); } }
        public string Theme { get { return theme; } set { Set(ref theme, value, "Theme"); } }
        public string ThemeTip { get { return themeTip; } set { Set(ref themeTip, value, "ThemeTip"); } }
        public string How { get { return how; } set { Set(ref how, value, "How"); } }
        public string HowTip { get { return howTip; } set { Set(ref howTip, value, "HowTip"); } }
        public string HowTone { get { return howTone; } set { Set(ref howTone, value, "HowTone"); } }
        public string Running { get { return running; } set { Set(ref running, value, "Running"); } }
        public string RunTip { get { return runTip; } set { Set(ref runTip, value, "RunTip"); } }
        public string RunTone { get { return runTone; } set { Set(ref runTone, value, "RunTone"); } }
        public string Script { get { return script; } set { Set(ref script, value, "Script"); } }
        public string ScriptTone { get { return scriptTone; } set { Set(ref scriptTone, value, "ScriptTone"); } }
        public string ScriptTip { get { return scriptTip; } set { Set(ref scriptTip, value, "ScriptTip"); } }
        public object Swatch { get { return swatch; } set { Set(ref swatch, value, "Swatch"); } }
        public string ScriptState = "";
        public bool IsJellyfin;
        public object Target;
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Drawing a theme: its CSS backgrounds as WPF brushes, a small card and the big preview
# ---------------------------------------------------------------------------
function ConvertTo-WpfColour($C) {
    if (-not $C) { return [Windows.Media.Colors]::Transparent }
    return [Windows.Media.Color]::FromArgb([byte]$C.A, [byte]$C.R, [byte]$C.G, [byte]$C.B)
}

function ConvertTo-LayerBrush($Layer) {
    if ($Layer.Kind -eq 'solid') { $b = New-Object Windows.Media.SolidColorBrush (ConvertTo-WpfColour $Layer.Colour); $b.Freeze(); return $b }
    $stops = New-Object Windows.Media.GradientStopCollection
    foreach ($s in $Layer.Stops) { $stops.Add((New-Object Windows.Media.GradientStop (ConvertTo-WpfColour $s.Colour), ([double]$s.At))) }
    if ($Layer.Kind -eq 'radial') {
        $b = New-Object Windows.Media.RadialGradientBrush
        $b.GradientStops = $stops
        $b.Center = New-Object Windows.Point $Layer.X, $Layer.Y
        $b.GradientOrigin = $b.Center
        $b.RadiusX = 0.8; $b.RadiusY = 0.8
    } else {
        # CSS angles: 0deg points up, turning clockwise.
        $a = [double]$Layer.Angle * [Math]::PI / 180
        $dx = [Math]::Sin($a) / 2; $dy = - [Math]::Cos($a) / 2
        $b = New-Object Windows.Media.LinearGradientBrush
        $b.GradientStops = $stops
        $b.StartPoint = New-Object Windows.Point (0.5 - $dx), (0.5 - $dy)
        $b.EndPoint = New-Object Windows.Point (0.5 + $dx), (0.5 + $dy)
    }
    $b.Freeze()
    return $b
}

function New-LayerPanel($Layers, [double]$Radius = 0) {
    <# A Grid with a theme's background layers stacked (the CSS lists the top one first), on black. #>
    $g = New-Object Windows.Controls.Grid
    $base = New-Object Windows.Controls.Border
    $base.Background = [Windows.Media.Brushes]::Black; $base.CornerRadius = $Radius
    [void]$g.Children.Add($base)
    $list = @($Layers)
    for ($i = $list.Count - 1; $i -ge 0; $i--) {
        $bd = New-Object Windows.Controls.Border
        $bd.Background = ConvertTo-LayerBrush $list[$i]; $bd.CornerRadius = $Radius
        [void]$g.Children.Add($bd)
    }
    return $g
}

function New-SolidBrush($C, [double]$Opacity = 1) {
    $b = New-Object Windows.Media.SolidColorBrush (ConvertTo-WpfColour $C)
    $b.Opacity = $Opacity; $b.Freeze()
    return $b
}

function Get-Look([string]$Id) {
    <# A theme's colours (from the cache), worked out once. #>
    if (-not $script:Looks.ContainsKey($Id)) {
        $css = Read-CachedThemeCss $Id
        if (-not $css) { return $null }
        $script:Looks[$Id] = Get-ThemeLook $css
    }
    return $script:Looks[$Id]
}

function New-ThemeThumb($Look, [double]$W = 150, [double]$H = 84) {
    <# A small made-up app page in the theme: page, menu, header, text lines, a button and the accent. #>
    $root = New-Object Windows.Controls.Grid
    $root.Width = $W; $root.Height = $H
    $root.Clip = New-Object Windows.Media.RectangleGeometry (New-Object Windows.Rect 0, 0, $W, $H), 6, 6
    if (-not $Look -or -not $Look.Known) {
        $bd = New-Object Windows.Controls.Border; $bd.Background = Get-Brush 'Line'
        $tb = New-Object Windows.Controls.TextBlock; $tb.Text = 'No colours yet'; $tb.Foreground = Get-Brush 'Soft'; $tb.FontSize = 11; $tb.HorizontalAlignment = 'Center'; $tb.VerticalAlignment = 'Center'
        [void]$root.Children.Add($bd); [void]$root.Children.Add($tb)
        return $root
    }
    [void]$root.Children.Add((New-LayerPanel $Look.Page))
    $menu = New-LayerPanel $Look.Menu
    $menu.Width = $W * 0.24; $menu.HorizontalAlignment = 'Left'; $menu.Opacity = 0.9
    [void]$root.Children.Add($menu)
    $c = New-Object Windows.Controls.Canvas
    $text = New-SolidBrush $Look.Text; $muted = New-SolidBrush $Look.Muted 0.9
    $add = { param($x, $y, $w, $h, $brush, $r = 1.5) $rc = New-Object Windows.Shapes.Rectangle; $rc.Width = $w; $rc.Height = $h; $rc.RadiusX = $r; $rc.RadiusY = $r; $rc.Fill = $brush; [Windows.Controls.Canvas]::SetLeft($rc, $x); [Windows.Controls.Canvas]::SetTop($rc, $y); [void]$c.Children.Add($rc) }
    $mx = $W * 0.05
    for ($i = 0; $i -lt 4; $i++) { & $add $mx (14 + $i * 13) ($W * 0.13) 4 $(if ($i -eq 1) { New-SolidBrush $Look.Accent } else { $muted }) }
    $x0 = $W * 0.30
    & $add $x0 10 ($W * 0.36) 6 $text
    & $add $x0 26 ($W * 0.58) 4 $muted
    & $add $x0 36 ($W * 0.48) 4 $muted
    & $add $x0 46 ($W * 0.54) 4 $muted
    & $add $x0 ($H - 22) ($W * 0.26) 12 (New-SolidBrush $Look.Button) 4
    $dot = New-Object Windows.Shapes.Ellipse; $dot.Width = 10; $dot.Height = 10; $dot.Fill = New-SolidBrush $Look.Accent
    [Windows.Controls.Canvas]::SetLeft($dot, $W - 18); [Windows.Controls.Canvas]::SetTop($dot, 9); [void]$c.Children.Add($dot)
    & $add ($W * 0.62) ($H - 18) ($W * 0.3) 4 (New-SolidBrush $Look.Link)
    [void]$root.Children.Add($c)
    return $root
}

function New-ThemePreview($Look, [string]$Name, [string]$AppName = 'Radarr') {
    <# The big preview: a made-up app page in the theme, with real text so you can see how readable it is. #>
    $root = New-Object Windows.Controls.Grid
    $root.ClipToBounds = $true
    if (-not $Look -or -not $Look.Known) {
        $tb = New-Object Windows.Controls.TextBlock; $tb.Text = "No colours for $Name yet. Click Check for new themes."; $tb.Foreground = Get-Brush 'Soft'; $tb.HorizontalAlignment = 'Center'; $tb.VerticalAlignment = 'Center'
        [void]$root.Children.Add($tb); return $root
    }
    [void]$root.Children.Add((New-LayerPanel $Look.Page 6))
    $g = New-Object Windows.Controls.Grid
    [void]$g.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition -Property @{ Width = '170' }))
    [void]$g.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition))
    $text = New-SolidBrush $Look.Text; $muted = New-SolidBrush $Look.Muted; $link = New-SolidBrush $Look.Link; $accent = New-SolidBrush $Look.Accent
    $newText = { param($t, $brush, $size = 13, $weight = 'Normal', $margin = '0') $x = New-Object Windows.Controls.TextBlock; $x.Text = $t; $x.Foreground = $brush; $x.FontSize = $size; $x.FontWeight = $weight; $x.Margin = $margin; $x.TextTrimming = 'CharacterEllipsis'; $x }
    # The menu.
    $menuGrid = New-LayerPanel $Look.Menu
    $menuGrid.Opacity = 0.92
    $menu = New-Object Windows.Controls.StackPanel
    $menu.Margin = '14,14,10,10'
    [void]$menu.Children.Add((& $newText $AppName $text 17 'SemiBold' '0,0,0,14'))
    $items = 'Movies', 'Calendar', 'Activity', 'Wanted', 'Settings', 'System'
    for ($i = 0; $i -lt $items.Count; $i++) {
        $row = New-Object Windows.Controls.Border; $row.Padding = '8,5'; $row.CornerRadius = 4; $row.Margin = '0,0,0,2'
        if ($i -eq 0) { $row.Background = New-SolidBrush $Look.Accent 0.22; $row.BorderBrush = $accent; $row.BorderThickness = '3,0,0,0' }
        $row.Child = (& $newText $items[$i] $(if ($i -eq 0) { $text } else { $muted }) 13)
        [void]$menu.Children.Add($row)
    }
    [void]$menuGrid.Children.Add($menu)
    [void]$g.Children.Add($menuGrid)
    # The page: a header bar, a table, buttons, a link, a queue bar and a small panel.
    $page = New-Object Windows.Controls.DockPanel
    $page.Margin = '18,14,18,14'
    [Windows.Controls.Grid]::SetColumn($page, 1)
    $head = New-LayerPanel $Look.Header 6
    $head.Height = 44; $head.Margin = '0,0,0,12'; $head.Opacity = 0.95
    $hs = New-Object Windows.Controls.DockPanel; $hs.Margin = '14,0'
    $btn = New-Object Windows.Controls.Border; $btn.Background = New-SolidBrush $Look.Button; $btn.CornerRadius = 4; $btn.Padding = '14,5'; $btn.VerticalAlignment = 'Center'
    $btn.Child = (& $newText 'Add New' (New-SolidBrush $Look.ButtonText) 13 'SemiBold')
    [Windows.Controls.DockPanel]::SetDock($btn, 'Right')
    [void]$hs.Children.Add($btn)
    $ht = & $newText "Movies  $script:Dot  $Name" $text 15 'SemiBold'; $ht.VerticalAlignment = 'Center'
    [void]$hs.Children.Add($ht)
    [void]$head.Children.Add($hs)
    [Windows.Controls.DockPanel]::SetDock($head, 'Top')
    [void]$page.Children.Add($head)
    $foot = New-Object Windows.Controls.DockPanel; $foot.Margin = '0,10,0,0'
    [Windows.Controls.DockPanel]::SetDock($foot, 'Bottom')
    $card = New-LayerPanel $Look.Panel 6
    $card.Width = 210; $card.Height = 74
    $cs = New-Object Windows.Controls.StackPanel; $cs.Margin = '12,8'
    [void]$cs.Children.Add((& $newText 'Queue' $text 13 'SemiBold'))
    $bar = New-Object Windows.Controls.Grid; $bar.Height = 6; $bar.Margin = '0,8,0,6'
    $track = New-Object Windows.Controls.Border; $track.Background = New-SolidBrush $Look.Muted 0.3; $track.CornerRadius = 3
    $fill = New-Object Windows.Controls.Border; $fill.Background = New-SolidBrush $Look.Queue; $fill.CornerRadius = 3; $fill.HorizontalAlignment = 'Left'; $fill.Width = 120
    [void]$bar.Children.Add($track); [void]$bar.Children.Add($fill)
    [void]$cs.Children.Add($bar)
    [void]$cs.Children.Add((& $newText '2 downloading, 61%' $muted 12))
    [void]$card.Children.Add($cs)
    [Windows.Controls.DockPanel]::SetDock($card, 'Right')
    [void]$foot.Children.Add($card)
    $links = New-Object Windows.Controls.StackPanel; $links.VerticalAlignment = 'Bottom'
    $lk = & $newText 'View all on the calendar' $link 13; $lk.TextDecorations = 'Underline'
    [void]$links.Children.Add($lk)
    [void]$links.Children.Add((& $newText 'Updated 2 minutes ago' $muted 12 'Normal' '0,4,0,0'))
    [void]$foot.Children.Add($links)
    [void]$page.Children.Add($foot)
    $table = New-Object Windows.Controls.StackPanel
    $hdr = New-Object Windows.Controls.Grid
    foreach ($wdt in '*', '70', '110') { [void]$hdr.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition -Property @{ Width = $wdt })) }
    $cols = 'Title', 'Year', 'Status'
    for ($i = 0; $i -lt 3; $i++) { $t = & $newText $cols[$i] $muted 12 'SemiBold'; [Windows.Controls.Grid]::SetColumn($t, $i); [void]$hdr.Children.Add($t) }
    [void]$table.Children.Add($hdr)
    $films = @(@('The Lighthouse Keeper', '1931', 'Downloaded'), @('Harbour Lights', '1946', 'Missing'), @('A Night at the Fair', '1952', 'Downloading'), @('The Paper Kite', '1938', 'Downloaded'))
    foreach ($f in $films) {
        $r = New-Object Windows.Controls.Grid; $r.Margin = '0,7,0,0'
        foreach ($wdt in '*', '70', '110') { [void]$r.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition -Property @{ Width = $wdt })) }
        $t1 = & $newText $f[0] $text 13; $t2 = & $newText $f[1] $muted 13
        $tone = switch ($f[2]) { 'Downloaded' { $accent } 'Downloading' { New-SolidBrush $Look.Queue } default { $muted } }
        $t3 = & $newText $f[2] $tone 13 'SemiBold'
        [Windows.Controls.Grid]::SetColumn($t2, 1); [Windows.Controls.Grid]::SetColumn($t3, 2)
        [void]$r.Children.Add($t1); [void]$r.Children.Add($t2); [void]$r.Children.Add($t3)
        [void]$table.Children.Add($r)
    }
    [void]$page.Children.Add($table)
    [void]$g.Children.Add($page)
    [void]$root.Children.Add($g)
    $root.Clip = $null
    return $root
}

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window: your apps on the left, the theme gallery and preview on the right
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1840" Height="1180" MinWidth="1420" MinHeight="900" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <Grid>
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>

    <!-- Top bar -->
    <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnRead" Margin="0,0,8,0" ToolTip="Read the compose file, the .env and Docker again (F5)">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72C;" Style="{StaticResource IconText}"/><TextBlock Text="Read again"/></StackPanel>
          </Button>
          <Button x:Name="BtnSettings" Content="Settings" ToolTip="Your compose file, .env file, project, Jellyfin and the look"/>
          <Button x:Name="BtnHelp" Content="Help" ToolTip="How it works (F1)"/>
          <Button x:Name="BtnAbout" Content="About" Margin="0"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="40" Height="40" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Container Theme Picker" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSub" Text="One theme.park theme for all your Docker apps and Jellyfin" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>

    <Grid Grid.Row="1" Margin="16,14,16,8">
      <Grid.ColumnDefinitions><ColumnDefinition Width="640"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>

      <!-- Your apps -->
      <Border Style="{StaticResource Card}">
        <DockPanel Margin="14,12,8,12">
          <DockPanel DockPanel.Dock="Top" Margin="0,0,8,4">
            <TextBlock Text="Your apps" FontSize="16" FontWeight="SemiBold"/>
          </DockPanel>
          <TextBlock x:Name="TxtStack" DockPanel.Dock="Top" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,0,8,8"/>
          <StackPanel DockPanel.Dock="Bottom" Margin="0,10,8,0">
            <WrapPanel>
              <Button x:Name="BtnAll" Content="Select all" Style="{StaticResource Small}" Margin="0,0,6,6"/>
              <Button x:Name="BtnNone" Content="Unselect all" Style="{StaticResource Small}" Margin="0,0,14,6"/>
              <Button x:Name="BtnOwn" Content="Own theme for this app" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Give the app you clicked the theme picked in the gallery, and only that app"/>
              <Button x:Name="BtnShared" Content="Back to the shared theme" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="The app you clicked follows the shared theme again"/>
            </WrapPanel>
            <WrapPanel>
              <Button x:Name="BtnScripts" Style="{StaticResource Small}" Margin="0,0,6,0" ToolTip="Fetch theme.park's newest hotio scripts (asks first; the old ones are backed up)">
                <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE896;" Style="{StaticResource IconText}"/><TextBlock x:Name="TxtScriptsButton" Text="Update scripts"/></StackPanel>
              </Button>
              <Button x:Name="BtnLatest" Style="{StaticResource Small}" Margin="0" ToolTip="Recreate the ticked apps so they get theme.park's newest files (asks first)">
                <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE777;" Style="{StaticResource IconText}"/><TextBlock Text="Recreate to get the latest"/></StackPanel>
              </Button>
            </WrapPanel>
          </StackPanel>
          <Border DockPanel.Dock="Top" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="10,4,22,6">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="30"/><ColumnDefinition Width="*"/><ColumnDefinition Width="150"/><ColumnDefinition Width="104"/><ColumnDefinition Width="96"/><ColumnDefinition Width="120"/></Grid.ColumnDefinitions>
              <TextBlock Grid.Column="1" Text="App" Style="{StaticResource Head}"/>
              <TextBlock Grid.Column="2" Text="Theme now" Style="{StaticResource Head}"/>
              <TextBlock Grid.Column="3" Text="How" Style="{StaticResource Head}"/>
              <TextBlock Grid.Column="4" Text="Running" Style="{StaticResource Head}"/>
              <TextBlock Grid.Column="5" Text="Script" Style="{StaticResource Head}"/>
            </Grid>
          </Border>
          <Grid>
            <ListBox x:Name="LstApps" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ItemTemplate>
                <DataTemplate>
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition Width="30"/><ColumnDefinition Width="*"/><ColumnDefinition Width="150"/><ColumnDefinition Width="104"/><ColumnDefinition Width="96"/><ColumnDefinition Width="120"/></Grid.ColumnDefinitions>
                    <CheckBox IsChecked="{Binding Ticked, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" VerticalAlignment="Center" ToolTip="Tick to change this app"/>
                    <StackPanel Grid.Column="1" Margin="0,0,8,0">
                      <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                      <TextBlock Text="{Binding App}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center" ToolTip="{Binding ThemeTip}" Background="Transparent">
                      <Border Width="16" Height="16" CornerRadius="4" Background="{Binding Swatch}" BorderBrush="{Line}" BorderThickness="1" Margin="0,0,8,0"/>
                      <TextBlock Text="{Binding Theme}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" MaxWidth="120"/>
                    </StackPanel>
                    <TextBlock x:Name="HowText" Grid.Column="3" Text="{Binding How}" VerticalAlignment="Center" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" ToolTip="{Binding HowTip}" Background="Transparent"/>
                    <TextBlock x:Name="Run" Grid.Column="4" Text="{Binding Running}" VerticalAlignment="Center" FontSize="12.5" Foreground="{Soft}" TextWrapping="Wrap" ToolTip="{Binding RunTip}" Background="Transparent" Margin="0,0,6,0"/>
                    <TextBlock x:Name="Scr" Grid.Column="5" Text="{Binding Script}" VerticalAlignment="Center" FontSize="12.5" Foreground="{Soft}" TextWrapping="Wrap" ToolTip="{Binding ScriptTip}"/>
                  </Grid>
                  <DataTemplate.Triggers>
                    <DataTrigger Binding="{Binding RunTone}" Value="Good"><Setter TargetName="Run" Property="Foreground" Value="{Good}"/></DataTrigger>
                    <DataTrigger Binding="{Binding RunTone}" Value="Warn"><Setter TargetName="Run" Property="Foreground" Value="{Warn}"/></DataTrigger>
                    <DataTrigger Binding="{Binding ScriptTone}" Value="Good"><Setter TargetName="Scr" Property="Foreground" Value="{Good}"/></DataTrigger>
                    <DataTrigger Binding="{Binding ScriptTone}" Value="Warn"><Setter TargetName="Scr" Property="Foreground" Value="{Warn}"/></DataTrigger>
                    <DataTrigger Binding="{Binding HowTone}" Value="Warn"><Setter TargetName="HowText" Property="Foreground" Value="{Warn}"/></DataTrigger>
                  </DataTemplate.Triggers>
                </DataTemplate>
              </ListBox.ItemTemplate>
            </ListBox>
            <StackPanel x:Name="PanelEmpty" VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="440" Visibility="Collapsed">
              <TextBlock x:Name="TxtEmpty" TextWrapping="Wrap" TextAlignment="Center" Margin="0,0,0,14" FontSize="15"/>
              <Button x:Name="BtnEmpty" Style="{StaticResource Accent}" HorizontalAlignment="Center" Margin="0" Content="Settings"/>
            </StackPanel>
          </Grid>
        </DockPanel>
      </Border>

      <!-- Themes and the preview -->
      <Grid Grid.Column="2">
        <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="12"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Border Style="{StaticResource Card}">
          <DockPanel Margin="14,12,6,10">
            <DockPanel DockPanel.Dock="Top" Margin="0,0,8,4">
              <Button x:Name="BtnCheck" DockPanel.Dock="Right" Style="{StaticResource Small}" Margin="0" ToolTip="Fetch theme.park's current list of themes and their colours from its GitHub repo">
                <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE895;" Style="{StaticResource IconText}"/><TextBlock Text="Check for new themes"/></StackPanel>
              </Button>
              <TextBlock Text="theme.park themes" FontSize="16" FontWeight="SemiBold" VerticalAlignment="Center"/>
            </DockPanel>
            <TextBlock x:Name="TxtChecked" DockPanel.Dock="Top" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,0,8,8"/>
            <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="0,0,8,10">
              <Grid Width="260">
                <TextBox x:Name="TxtSearch" Height="34"/>
                <TextBlock x:Name="TxtSearchHint" Text="Search themes" Foreground="{Soft}" Margin="10,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
              </Grid>
              <Button x:Name="BtnClearSearch" Content="Clear" Style="{StaticResource Small}" Margin="6,0,14,0" IsEnabled="False"/>
              <TextBlock Text="Show" VerticalAlignment="Center" Margin="0,0,8,0" Foreground="{Soft}"/>
              <ComboBox x:Name="CmbShow" Width="210">
                <ComboBoxItem Content="All themes" Tag="All" IsSelected="True"/><ComboBoxItem Content="theme.park's own" Tag="Main"/><ComboBoxItem Content="Community themes" Tag="Community"/><ComboBoxItem Content="New since the last check" Tag="New"/>
              </ComboBox>
            </StackPanel>
            <ScrollViewer x:Name="ScrGallery" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
              <WrapPanel x:Name="PanelThemes" Margin="0,0,6,0"/>
            </ScrollViewer>
          </DockPanel>
        </Border>
        <Border Grid.Row="2" Style="{StaticResource Card}">
          <Grid Margin="14,12,14,12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="330"/></Grid.ColumnDefinitions>
            <Border x:Name="PreviewHost" Height="290" CornerRadius="6" BorderBrush="{Line}" BorderThickness="1"/>
            <DockPanel Grid.Column="2">
              <StackPanel DockPanel.Dock="Top">
                <TextBlock x:Name="TxtPickName" FontSize="18" FontWeight="SemiBold" TextWrapping="Wrap"/>
                <TextBlock x:Name="TxtPickNote" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,4,0,0"/>
                <TextBlock x:Name="TxtAddonHead" Text="Add-ons" Style="{StaticResource Section}" Margin="0,14,0,4"/>
                <TextBlock x:Name="TxtAddonNote" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap"/>
                <StackPanel x:Name="PanelAddons" Margin="0,4,0,0"/>
                <Button x:Name="BtnAddons" Content="Save add-ons" Style="{StaticResource Small}" HorizontalAlignment="Left" Margin="0,8,0,0" ToolTip="Set the ticked add-ons for the app you clicked (asks first)"/>
              </StackPanel>
              <StackPanel DockPanel.Dock="Bottom">
                <Button x:Name="BtnApply" Style="{StaticResource Accent}" Padding="18,9" Margin="0,0,0,8" HorizontalAlignment="Stretch" ToolTip="Set this theme for every ticked app (shows the changes and asks first)">
                  <DockPanel><TextBlock DockPanel.Dock="Left" Text="&#xE790;" Style="{StaticResource IconText}"/><TextBlock x:Name="TxtApply" Text="Apply" TextWrapping="Wrap"/></DockPanel>
                </Button>
                <Button x:Name="BtnUndo" Margin="0" HorizontalAlignment="Stretch" ToolTip="Put back the files (and Jellyfin's CSS) the last change wrote">
                  <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE7A7;" Style="{StaticResource IconText}"/><TextBlock Text="Undo last change"/></StackPanel>
                </Button>
              </StackPanel>
              <Border/>
            </DockPanel>
          </Grid>
        </Border>
      </Grid>
    </Grid>

    <!-- Docker output -->
    <Border Grid.Row="2" Style="{StaticResource Card}" Margin="16,0,16,12">
      <DockPanel Margin="14,8,8,10">
        <DockPanel DockPanel.Dock="Top" Margin="0,0,6,6">
          <Button x:Name="BtnClearLog" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="0" ToolTip="Empty the output box"/>
          <TextBlock Text="Docker output" FontWeight="SemiBold" VerticalAlignment="Center"/>
        </DockPanel>
        <TextBox x:Name="TxtLog" Height="96" IsReadOnly="True" TextWrapping="NoWrap" VerticalContentAlignment="Top" Padding="8,6" FontFamily="Cascadia Mono, Consolas" FontSize="12.5"
                 VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" AcceptsReturn="True"/>
      </DockPanel>
    </Border>

    <!-- Status bar -->
    <Border Grid.Row="3" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,7">
      <DockPanel>
        <StackPanel x:Name="PanelBusy" DockPanel.Dock="Right" Orientation="Horizontal" Visibility="Collapsed" Margin="16,0,0,0">
          <ProgressBar x:Name="BarBusy" Width="200" IsIndeterminate="True" VerticalAlignment="Center"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" Foreground="{Soft}" FontSize="13" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      </DockPanel>
    </Border>
  </Grid>
</Window>
'@

function Hide-HomePath([string]$Text) {
    <# Demo only: show your user folder as %USERPROFILE%, so Demo screenshots don't carry your name. #>
    if (-not $script:DemoMode -or -not $Text) { return $Text }
    if (-not $script:HomeForms) {
        $forms = @([string]$env:USERPROFILE)
        try { $forms += (New-Object -ComObject Scripting.FileSystemObject).GetFolder($env:USERPROFILE).ShortPath } catch { Write-Verbose 'No short path' }
        $script:HomeForms = @($forms | Where-Object { $_ } | Sort-Object Length -Descending)
    }
    foreach ($f in $script:HomeForms) { $Text = [regex]::Replace($Text, [regex]::Escape($f), '%USERPROFILE%', 'IgnoreCase') }
    return $Text
}

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $Text = Hide-HomePath $Text
    $script:UI.TxtStatus.Text = $Text
    $script:UI.TxtStatus.Foreground = Get-Brush $Tone
    $script:UI.TxtStatus.ToolTip = $Text
}

function Invoke-Safely([scriptblock]$Action) {
    <# Every click and key goes through this: if something goes wrong the app says so and writes the log, instead of closing. #>
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        if ($script:UI) { Set-Status "Something went wrong: $($_.Exception.Message)" 'Bad' }
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function Add-LogLine([string]$Line) {
    $tb = $script:UI.TxtLog
    $tb.AppendText($(if ($tb.Text) { "`r`n" } else { '' }) + (Hide-HomePath $Line))
    $tb.ScrollToEnd()
}

# ---------------------------------------------------------------------------
#  Background work: a runspace with its own copy of the engine
# ---------------------------------------------------------------------------
$script:Job = $null
$script:EngineText = [regex]::Match([IO.File]::ReadAllText($PSCommandPath), '(?s)#region ENGINE\r?\n(.*?)#endregion ENGINE').Groups[1].Value

function Start-Work {
    <# Runs $Work ($Data, $Sync) in the background. $Sync.Log lines go to the output box; when it's done,
       $Then runs here with ($Result, $Error). Only one at a time. #>
    param([string]$Kind, [string]$Status, [scriptblock]$Work, $Data, [scriptblock]$Then)
    if (Test-Busy) { Set-Status 'Still busy with the last thing. Try again in a moment.' 'Warn'; return }
    $sync = [hashtable]::Synchronized(@{ Log = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList)); Done = $false; Result = $null; Error = ''; Status = '' })
    $vars = @{}
    foreach ($n in 'AppVersion', 'DataDir', 'HistoryDir', 'CacheDir', 'LogPath', 'TestMode', 'DemoMode', 'DockerHost') { $vars[$n] = (Get-Variable -Name $n -Scope Script).Value }
    $boot = {
        param($EngineText, $Vars, $Sync, $WorkText, $Data)
        $ErrorActionPreference = 'Stop'
        foreach ($k in $Vars.Keys) { Set-Variable -Name $k -Value $Vars[$k] -Scope Script }
        . ([scriptblock]::Create($EngineText))
        try { $Sync.Result = & ([scriptblock]::Create($WorkText)) $Data $Sync }
        catch { $Sync.Error = $_.Exception.Message; Write-AppLog "Error ($($_.InvocationInfo.ScriptLineNumber)): $($_.Exception.Message)" }
        finally { $Sync.Done = $true }
    }
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($boot.ToString()).AddArgument($script:EngineText).AddArgument($vars).AddArgument($sync).AddArgument($Work.ToString()).AddArgument($Data)
    $script:Job = @{ Kind = $Kind; Sync = $sync; PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Then = $Then }
    $script:UI.PanelBusy.Visibility = 'Visible'
    if ($Status) { Set-Status $Status }
    Update-Buttons
}

function Test-Busy { return [bool]$script:Job }   # until Watch-Work has finished with it

function Watch-Work {
    $j = $script:Job
    if (-not $j) { return }
    while ($j.Sync.Log.Count) { $l = $j.Sync.Log[0]; $j.Sync.Log.RemoveAt(0); Add-LogLine ([string]$l) }
    if ($j.Sync.Status) { Set-Status $j.Sync.Status; $j.Sync.Status = '' }
    if (-not $j.Sync.Done) { return }
    try { [void]$j.PS.EndInvoke($j.Handle) } catch { Write-AppLog "Background work ended badly: $($_.Exception.Message)" }
    $j.PS.Dispose(); $j.RS.Dispose()
    $script:Job = $null
    $script:UI.PanelBusy.Visibility = 'Collapsed'
    Update-Buttons
    if ($j.Then) { & $j.Then $j.Sync.Result $j.Sync.Error }
}

# ---------------------------------------------------------------------------
#  Reading: the compose file and .env (here, quick), then Docker, Jellyfin and the
#  hotio scripts (in the background)
# ---------------------------------------------------------------------------
$script:Rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[Ctp.AppRow]'
$script:Looks = @{}
$script:Stack = $null
$script:Catalogue = $null
$script:Pick = ''

function Get-ThemeInfo([string]$Id) {
    if ($script:Catalogue) { foreach ($t in $script:Catalogue.Themes) { if ($t.Id -eq $Id) { return $t } } }
    return $null
}

function Read-Stack {
    <# Reads the compose file and .env and fills the list. Then asks Docker, Jellyfin and GitHub in the background
       (not with -NoState: then the caller starts something else first). #>
    param([switch]$NoState)
    $ui = $script:UI
    $script:Rows.Clear()
    $script:Stack = $null
    $cp = $script:Settings.ComposeFile
    if (-not $cp) { Show-Empty 'Pick your docker compose file in Settings to begin.'; Update-Buttons; return }
    if (-not (Test-Path -LiteralPath $cp -PathType Leaf)) { Show-Empty "There's no compose file at $cp any more. Pick it again in Settings."; Update-Buttons; return }
    $envPath = Get-EnvPath
    $envDoc = Read-TextFile $envPath
    $vars = Get-EnvValues $envDoc
    $compose = Read-ComposeFile $cp
    $themed = @(Get-ThemedServices $compose $vars (Split-Path -Parent $cp))
    $script:Stack = [pscustomobject]@{ ComposePath = $cp; EnvPath = $envPath; EnvExists = $envDoc.Existed; Vars = $vars; Compose = $compose; Themed = $themed; Master = (-not $envDoc.Existed -and (Test-MasterFolder (Split-Path -Parent $envPath))) }
    foreach ($t in $themed) {
        $r = New-Object Ctp.AppRow
        $r.Name = $t.Name; $r.App = $t.App; $r.Target = $t
        $r.How = switch ($t.Kind) { 'mod' { 'linuxserver mod' } 'hotio' { 'hotio script' } default { 'Theme setting only' } }
        $r.HowTip = switch ($t.Kind) { 'mod' { 'Themed by theme.park''s linuxserver mod (DOCKER_MODS). It fetches theme.park''s newest files each time the container is made.' } 'hotio' { 'Themed by theme.park''s 98-themepark script, mounted into the container from a folder (see the Script column).' } default { 'Only has a TP_THEME line, with no theme.park mod or script. The theme is set, but the app may need a mod or script to use it.' } }
        if (@($t.Duplicates).Count) {
            $r.How += "`n$(@($t.Duplicates) -join ', ') twice"
            $r.HowTone = 'Warn'
            $r.HowTip = "$($t.Name) has $(@($t.Duplicates) -join ', ') more than once in its environment: section. Docker uses only the last one, so the others are lost." + $(if (@($t.Duplicates) -contains 'DOCKER_MODS') { "`nJoin the mods into one line with | between them, such as DOCKER_MODS=linuxserver/mods:<app>-ffmpeg|ghcr.io/themepark-dev/theme.park:<app>" } else { '' })
        }
        $r.Ticked = -not ($script:Settings.Unticked -contains $t.Name)
        $r.Running = 'Checking...'
        $r.Script = if ($t.Kind -eq 'hotio') { 'Checking...' } else { '' }
        Set-RowTheme $r $t
        $script:Rows.Add($r)
    }
    if ($script:Settings.JellyfinUrl) {
        $r = New-Object Ctp.AppRow
        $r.Name = 'Jellyfin'; $r.App = 'custom CSS (Branding)'; $r.How = 'custom CSS'; $r.HowTip = 'Themed by theme.park lines in Jellyfin''s custom CSS (Dashboard > General > Branding).'; $r.IsJellyfin = $true
        $r.Ticked = -not ($script:Settings.Unticked -contains '#jellyfin')
        $r.Running = 'Checking...'; $r.Theme = 'Checking...'
        $script:Rows.Add($r)
    }
    $envNote = if ($script:Stack.Master) { "$(Split-Path -Parent $envPath) is a master folder (Env_* templates, no .env)" } elseif ($envDoc.Existed) { "variables from $envPath" } else { "no .env yet at $envPath" }
    $ui.TxtStack.Text = Hide-HomePath "$cp  $script:Dot  $envNote  $script:Dot  project: $(if ($script:Settings.Project) { $script:Settings.Project } else { 'not set (Settings > Detect)' })  $script:Dot  Docker: $(if ($script:Settings.DockerHost) { $script:Settings.DockerHost } else { 'this PC' })"
    $ui.TxtSub.Text = if ($script:DemoMode) { 'Demo: a made-up stack, a pretend Docker and a pretend Jellyfin. Nothing real is touched.' } else { "$(Get-Plural $themed.Count 'themed app' 'themed apps') in $(Split-Path -Leaf $cp)" }
    if (-not $script:Rows.Count) { Show-Empty "Nothing in $(Split-Path -Leaf $cp) is themed by theme.park yet: no TP_THEME lines, theme.park mods or hotio scripts." } else { $ui.PanelEmpty.Visibility = 'Collapsed' }
    Update-Gallery
    Update-Buttons
    if (-not $NoState) { Start-StateRead }
}

function Set-RowTheme($Row, $T) {
    $Row.Theme = $T.Theme + $(if ($T.OwnVar) { '  (own)' } else { '' })
    $how = if ($T.Chain.Kind -eq 'none') { 'No TP_THEME line, so theme.park uses organizr. Apply adds one.' }
           elseif ($T.Chain.Kind -eq 'literal') { "TP_THEME=$($T.ThemeRaw) is written in the compose file." }
           else { "TP_THEME=$($T.ThemeRaw)$(if ($T.UsedVar) { ", so $($T.UsedVar) in the .env" })" }
    if ($T.Community) { $how += "`nCommunity theme (TP_COMMUNITY_THEME is on)." }
    if ($T.Addons.Count) { $how += "`nAdd-ons: $($T.Addons -join ', ')" }
    $Row.ThemeTip = $how
    $look = Get-Look $T.Theme
    $Row.Swatch = if ($look -and $look.Known) { New-SolidBrush $look.Accent } else { Get-Brush 'Line' }
}

function Show-Empty([string]$Text) {
    $script:UI.TxtEmpty.Text = $Text
    $script:UI.PanelEmpty.Visibility = 'Visible'
    $script:UI.TxtStack.Text = ''
}

function Start-StateRead {
    <# Docker (which containers run), Jellyfin's CSS and the hotio scripts compared with GitHub's. #>
    if (-not $script:Stack) { return }
    $maps = ConvertFrom-PathMapText $script:Settings.PathMap
    $data = @{
        Project = $script:Settings.Project; JellyfinUrl = $script:Settings.JellyfinUrl; JellyfinKey = (Unprotect-Secret $script:Settings.JellyfinKey)
        Scripts = @($script:Stack.Themed | Where-Object { $_.Kind -eq 'hotio' -and $_.ScriptPath } | ForEach-Object { @{ Name = $_.Name; App = $_.App; Path = (Convert-HostPath $_.ScriptPath $maps); HostPath = $_.ScriptPath } })
        Catalogue = $script:Catalogue
    }
    Start-Work -Kind 'state' -Status 'Asking Docker, Jellyfin and theme.park...' -Data $data -Work {
        param($D, $Sync)
        $out = @{ States = $null; DockerError = ''; Jellyfin = $null; JellyfinError = ''; Scripts = @{} }
        try { $out.States = Get-ContainerStates $D.Project; if ($null -eq $out.States -and $D.Project) { $out.DockerError = "$(Get-DockerLabel $script:DockerHost) couldn't be asked (the log says why; Settings > Docker on > Test)." } } catch { $out.DockerError = $_.Exception.Message }
        if ($D.JellyfinUrl) {
            try { $out.Jellyfin = [string](Get-JellyfinBranding $D.JellyfinUrl $D.JellyfinKey).CustomCss } catch { $out.JellyfinError = $_.Exception.Message }
        }
        $latest = @{}
        foreach ($s in $D.Scripts) {
            $res = @{ State = ''; Tip = '' }
            $p = $s.Path -replace '/', '\'
            $local = $p -match '^[A-Za-z]:\\|^\\\\'
            if (-not $local) { $res.State = 'remote'; $res.Tip = "$($s.Path) is a folder on the Docker machine, not one this PC can read. In Settings > NAS paths, say where that folder is on this PC (such as /volume1/homes/me = J:\)." }
            elseif (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $res.State = 'missing'; $res.Tip = "There's no script at $p." }
            else {
                try {
                    if (-not $latest.ContainsKey($s.App)) { $latest[$s.App] = Get-LatestHotioScript $s.App $D.Catalogue }
                    $same = Compare-ScriptText ([IO.File]::ReadAllBytes($p)) $latest[$s.App]
                    $res.State = if ($same) { 'same' } else { 'newer' }
                    $res.Tip = if ($same) { "$p is the same as theme.park's newest $($s.App) script." } else { "theme.park's GitHub has a newer $($s.App) script than $p. Click Update scripts to get it (your copy is backed up first)." }
                    $res.Latest = $latest[$s.App]; $res.Path = $p
                } catch { $res.State = 'unknown'; $res.Tip = $_.Exception.Message }
            }
            $out.Scripts[$s.Name] = $res
        }
        return $out
    } -Then {
        param($R, $Err)
        if ($Err) { Set-Status "Couldn't finish reading: $Err" 'Warn'; return }
        $script:StateResult = $R
        foreach ($row in $script:Rows) {
            if ($row.IsJellyfin) {
                if ($R.JellyfinError) { $row.Running = 'Not reachable'; $row.RunTip = "Jellyfin didn't answer at $($script:Settings.JellyfinUrl)."; $row.RunTone = 'Warn'; $row.Theme = '?'; $row.ThemeTip = "Jellyfin didn't answer: $($R.JellyfinError)" }
                else {
                    $t = Get-CssTheme $R.Jellyfin
                    $row.Running = 'Reachable'; $row.RunTip = "Jellyfin answered at $($script:Settings.JellyfinUrl)."; $row.RunTone = 'Good'
                    $row.Theme = if ($t.Theme) { $t.Theme } else { 'none' }
                    $row.ThemeTip = if ($t.Theme) { "Jellyfin's custom CSS uses theme.park's $($t.Theme) theme." } else { "Jellyfin's custom CSS has no theme.park theme yet." }
                    $look = if ($t.Theme) { Get-Look $t.Theme } else { $null }
                    $row.Swatch = if ($look -and $look.Known) { New-SolidBrush $look.Accent } else { Get-Brush 'Line' }
                }
                continue
            }
            if ($null -eq $R.States) { $row.Running = 'Unknown'; $row.RunTip = $(if ($script:Settings.Project) { "$(Get-DockerLabel $script:DockerHost) couldn't be asked. Settings > Docker on > Test." } else { 'Set the project name in Settings to see which apps are running.' }); $row.RunTone = 'Soft' }
            elseif ($R.States.ContainsKey($row.Name)) { $st = [string]$R.States[$row.Name]; $row.Running = $(if ($st) { $st.Substring(0, 1).ToUpperInvariant() + $st.Substring(1) } else { 'Unknown' }); $row.RunTip = "$(Get-DockerLabel $script:DockerHost) says the container is $st."; $row.RunTone = $(if ($st -eq 'running') { 'Good' } else { 'Warn' }) }
            else { $row.Running = 'No container'; $row.RunTip = "$(Get-DockerLabel $script:DockerHost) has no container for $($row.Name) in the project ""$($script:Settings.Project)"". It's in the compose file but isn't set up or running. Recreate leaves it out."; $row.RunTone = 'Warn' }
            if ($R.Scripts.ContainsKey($row.Name)) {
                $s = $R.Scripts[$row.Name]
                $row.ScriptState = $s.State; $row.ScriptTip = $s.Tip
                switch ($s.State) {
                    'same' { $row.Script = 'Script up to date'; $row.ScriptTone = 'Good' }
                    'newer' { $row.Script = 'Script update available'; $row.ScriptTone = 'Warn' }
                    'missing' { $row.Script = 'Script file missing'; $row.ScriptTone = 'Warn' }
                    'remote' { $row.Script = 'Script folder unknown'; $row.ScriptTone = 'Soft' }
                    default { $row.Script = "Couldn't check script"; $row.ScriptTone = 'Soft' }
                }
            } elseif ($row.Target.Kind -eq 'hotio') { $row.Script = 'No script mounted'; $row.ScriptTip = 'This hotio app has no volume onto /etc/cont-init.d/98-themepark, so theme.park''s script isn''t loaded.' }
        }
        $msg = @()
        if ($R.DockerError) { $msg += "Docker: $($R.DockerError)" } elseif (-not $script:Settings.Project) { $msg += 'Set the project name in Settings to see which apps are running.' }
        if ($R.JellyfinError) { $msg += "Jellyfin didn't answer." }
        $dupes = @($script:Stack.Themed | Where-Object { @($_.Duplicates).Count })
        if ($dupes.Count) { $msg += "$(($dupes | ForEach-Object { "$($_.Name) has $(@($_.Duplicates) -join ', ') twice" }) -join '; '): Docker uses only the last one (hover over How)." }
        $newer = @($R.Scripts.Values | Where-Object { $_.State -eq 'newer' }).Count
        if ($newer) { $msg += "$(Get-Plural $newer 'hotio script has' 'hotio scripts have') an update available: click Update scripts." }
        Set-Status $(if ($msg) { $msg -join '  ' } else { "Read $(Get-Plural $script:Rows.Count 'app' 'apps')." }) $(if ($R.DockerError -or $R.JellyfinError) { 'Warn' } else { 'Soft' })
        Update-Gallery
        Update-Buttons
    }
}

# ---------------------------------------------------------------------------
#  The theme list and colours, fresh from theme.park's GitHub each start
# ---------------------------------------------------------------------------
function Start-ThemeCheck([switch]$ThenState) {
    $script:AfterThemes = [bool]$ThenState
    Start-Work -Kind 'themes' -Status "Checking theme.park's GitHub for themes..." -Data @{} -Work {
        param($D, $Sync)
        $out = @{ Catalogue = $null; Error = ''; Failed = @() }
        try { $out.Catalogue = Update-ThemeCatalogue }
        catch { $out.Error = $_.Exception.Message; return $out }
        $i = 0
        foreach ($t in $out.Catalogue.Themes) {
            $i++
            $Sync.Status = "Fetching theme colours: $i of $($out.Catalogue.Themes.Count) ($($t.Name))"
            try { [void](Update-ThemeCss $t) } catch { $out.Failed += $t.Name }
        }
        return $out
    } -Then {
        param($R, $Err)
        if ($Err -or $R.Error) {
            if (-not $script:Catalogue) { $script:Catalogue = Read-CachedCatalogue }
            if (-not $script:Catalogue) { $script:Catalogue = Get-BuiltInCatalogue }
            Set-Status "Couldn't check theme.park for new themes ($($Err + $R.Error)). Using the copy from $(Format-Checked $script:Catalogue)." 'Warn'
        } else {
            $script:Catalogue = $R.Catalogue
            $script:Looks = @{}
            if ($R.Failed.Count) { Set-Status "Themes checked. Couldn't fetch the colours of $($R.Failed -join ', ') (the last ones fetched are used)." 'Warn' }
            else { Set-Status "Themes checked: $(Get-Plural $script:Catalogue.Themes.Count 'theme' 'themes')$(if ($script:Catalogue.NewIds.Count) { ", $($script:Catalogue.NewIds.Count) new" })." 'Good' }
        }
        foreach ($row in $script:Rows) { if (-not $row.IsJellyfin) { Set-RowTheme $row $row.Target } }
        Update-Gallery -Rebuild
        Update-Preview
        if ($script:AfterThemes) { $script:AfterThemes = $false; Read-Stack }
    }
}

function Format-Checked($Cat) {
    if (-not $Cat -or -not $Cat.CheckedAt) { return 'the built-in list' }
    try { return ([datetime]$Cat.CheckedAt).ToString('d MMM yyyy HH:mm') } catch { return $Cat.CheckedAt }
}

function Update-Gallery([switch]$Rebuild) {
    <# The theme cards, filtered by Search and Show, with Community, New and In use marks. #>
    $ui = $script:UI
    $cat = $script:Catalogue
    if (-not $cat) { return }
    $used = @{}
    foreach ($r in $script:Rows) { $id = ($r.Theme -replace '\s+\(own\)$', ''); if ($id -and $id -notin '...', '?', 'none') { $used[$id] = $true } }
    $ui.TxtChecked.Text = "Themes checked $(Format-Checked $cat)  $script:Dot  $(Get-Plural $cat.Themes.Count 'theme' 'themes')$(if ($cat.NewIds.Count) { "  $script:Dot  $($cat.NewIds.Count) new: $(($cat.Themes | Where-Object { $_.Id -in $cat.NewIds } | ForEach-Object { $_.Name }) -join ', ')" })$(if ($cat.Source -and $cat.Source -ne 'built in') { "  $script:Dot  from $(([Uri]$cat.Source).Host)" })"
    if ($Rebuild -or -not $script:Cards) {
        $script:Cards = @{}
        $ui.PanelThemes.Children.Clear()
        foreach ($t in $cat.Themes) {
            $b = New-Object Windows.Controls.Button
            $b.Margin = '0,0,12,12'; $b.Padding = '6'; $b.Tag = $t.Id
            $b.ToolTip = "$($t.Name)$(if ($t.Community) { ' (a community theme)' }): click to see it in the preview"
            $sp = New-Object Windows.Controls.StackPanel
            [void]$sp.Children.Add((New-ThemeThumb (Get-Look $t.Id)))
            $dp = New-Object Windows.Controls.DockPanel; $dp.Margin = '2,6,2,0'; $dp.Width = 150
            $marks = New-Object Windows.Controls.TextBlock; $marks.FontSize = 11; $marks.Foreground = Get-Brush 'Accent'; $marks.FontWeight = 'SemiBold'; $marks.VerticalAlignment = 'Center'
            [Windows.Controls.DockPanel]::SetDock($marks, 'Right')
            $nm = New-Object Windows.Controls.TextBlock; $nm.Text = $t.Name; $nm.FontSize = 13; $nm.TextTrimming = 'CharacterEllipsis'
            [void]$dp.Children.Add($marks); [void]$dp.Children.Add($nm)
            [void]$sp.Children.Add($dp)
            $sub = New-Object Windows.Controls.TextBlock; $sub.FontSize = 11; $sub.Foreground = Get-Brush 'Soft'; $sub.Margin = '2,1,2,0'; $sub.Text = $(if ($t.Community) { 'Community' } else { "theme.park's own" })
            [void]$sp.Children.Add($sub)
            $b.Content = $sp
            $b.Add_Click({ Invoke-Safely { Select-Theme ([string]$this.Tag) } })
            $script:Cards[$t.Id] = @{ Button = $b; Marks = $marks; Theme = $t }
            [void]$ui.PanelThemes.Children.Add($b)
        }
    }
    $q = $ui.TxtSearch.Text.Trim()
    $show = [string]$ui.CmbShow.SelectedItem.Tag
    $shown = 0
    foreach ($id in $script:Cards.Keys) {
        $c = $script:Cards[$id]; $t = $c.Theme
        $ok = (-not $q -or $t.Name -like "*$q*" -or $t.Id -like "*$q*")
        if ($show -eq 'Main' -and $t.Community) { $ok = $false }
        if ($show -eq 'Community' -and -not $t.Community) { $ok = $false }
        if ($show -eq 'New' -and $t.Id -notin $cat.NewIds) { $ok = $false }
        $c.Button.Visibility = if ($ok) { 'Visible' } else { 'Collapsed' }
        if ($ok) { $shown++ }
        $m = @(); if ($t.Id -in $cat.NewIds) { $m += 'New' }; if ($used.ContainsKey($id)) { $m += 'In use' }
        $c.Marks.Text = $m -join "  $script:Dot  "
        if ($id -eq $script:Pick) { $c.Button.BorderBrush = Get-Brush 'Accent'; $c.Button.BorderThickness = '2'; $c.Button.Background = Get-Brush 'Select' }
        else { $c.Button.ClearValue([Windows.Controls.Control]::BorderBrushProperty); $c.Button.ClearValue([Windows.Controls.Control]::BorderThicknessProperty); $c.Button.ClearValue([Windows.Controls.Control]::BackgroundProperty) }
    }
    if (-not $shown) { Set-Status $(if ($show -eq 'New') { 'No new themes since the last check.' } else { 'No themes match the search.' }) }
}

function Select-Theme([string]$Id) {
    $script:Pick = $Id
    Update-Preview
    Update-Gallery
    Update-Buttons
}

function Update-Preview {
    <# The big preview of the picked theme, and the add-ons of the app you clicked. #>
    $ui = $script:UI
    $t = Get-ThemeInfo $script:Pick
    $row = $ui.LstApps.SelectedItem
    $appName = if ($row -and -not $row.IsJellyfin) { (Get-Culture).TextInfo.ToTitleCase($row.App) } else { 'Radarr' }
    if ($t) {
        $ui.PreviewHost.Child = New-ThemePreview (Get-Look $t.Id) $t.Name $appName
        $ui.TxtPickName.Text = $t.Name
        $ui.TxtPickNote.Text = "TP_THEME=$($t.Id)$(if ($t.Community) { "`nA community theme: Apply also sets TP_COMMUNITY_THEME=true." } else { '' })"
    } else {
        $tb = New-Object Windows.Controls.TextBlock; $tb.Text = 'Click a theme to see it here.'; $tb.Foreground = Get-Brush 'Soft'; $tb.HorizontalAlignment = 'Center'; $tb.VerticalAlignment = 'Center'; $tb.FontSize = 15
        $ui.PreviewHost.Child = $tb
        $ui.TxtPickName.Text = 'No theme picked'
        $ui.TxtPickNote.Text = 'Click a theme in the gallery.'
    }
    # Add-ons for the app you clicked.
    $ui.PanelAddons.Children.Clear()
    $ui.BtnAddons.Visibility = 'Collapsed'
    if (-not $row -or $row.IsJellyfin) { $ui.TxtAddonNote.Text = 'Click an app in the list to see its theme.park add-ons.'; return }
    $list = @(); if ($script:Catalogue -and $script:Catalogue.Addons.ContainsKey($row.App)) { $list = @($script:Catalogue.Addons[$row.App]) }
    if (-not $list.Count) { $ui.TxtAddonNote.Text = "theme.park has no add-ons for $($row.App)."; return }
    $ui.TxtAddonNote.Text = "For $($row.Name):"
    foreach ($a in $list) {
        $cb = New-Object Windows.Controls.CheckBox
        $cb.Content = $a; $cb.Tag = $a; $cb.Margin = '0,4,0,0'; $cb.IsChecked = ($row.Target.Addons -contains $a)
        [void]$ui.PanelAddons.Children.Add($cb)
    }
    $ui.BtnAddons.Visibility = 'Visible'
}

function Update-Buttons {
    $ui = $script:UI
    if (-not $ui) { return }
    $busy = Test-Busy
    $ticked = @($script:Rows | Where-Object Ticked)
    $t = Get-ThemeInfo $script:Pick
    $ui.TxtApply.Text = if ($t) { "Apply $($t.Name) to $(Get-Plural $ticked.Count 'app' 'apps')" } else { 'Pick a theme to apply' }
    $ui.BtnApply.IsEnabled = -not $busy -and $t -and $ticked.Count -and $script:Stack
    $row = $ui.LstApps.SelectedItem
    $ui.BtnOwn.IsEnabled = -not $busy -and $t -and $row -and $script:Stack
    $ui.BtnShared.IsEnabled = -not $busy -and $row -and -not $row.IsJellyfin -and $row.Target.Chain.Kind -eq 'var' -and $row.Target.Chain.Vars.Count -gt 1
    $newer = @($script:Rows | Where-Object { $_.ScriptState -eq 'newer' })
    $ui.BtnScripts.IsEnabled = -not $busy -and $newer.Count
    $ui.TxtScriptsButton.Text = if ($newer.Count) { "Update $(Get-Plural $newer.Count 'script' 'scripts')" } else { 'Update scripts' }
    $ui.BtnLatest.IsEnabled = -not $busy -and @($ticked | Where-Object { -not $_.IsJellyfin }).Count -and $script:Stack
    $ui.BtnUndo.IsEnabled = -not $busy -and [bool](Get-LastChange)
    $ui.BtnRead.IsEnabled = -not $busy
    $ui.BtnCheck.IsEnabled = -not $busy
    $ui.BtnAddons.IsEnabled = -not $busy
    $ui.BtnAll.IsEnabled = $script:Rows.Count -gt 0; $ui.BtnNone.IsEnabled = $script:Rows.Count -gt 0
}

# ---------------------------------------------------------------------------
#  Changing things: show the plan, ask, back up, write, then offer to recreate
# ---------------------------------------------------------------------------
function New-StackPlan([string]$Title) {
    <# A plan with the compose file loaded fresh, and its themed services worked out again. #>
    $plan = New-ChangePlan $Title
    $compose = Read-ComposeFile $script:Stack.ComposePath
    $plan.Docs[$script:Stack.ComposePath] = $compose.Doc
    $vars = Get-EnvValues (Read-TextFile $script:Stack.EnvPath)
    $themed = @(Get-ThemedServices $compose $vars (Split-Path -Parent $script:Stack.ComposePath))
    return [pscustomobject]@{ Plan = $plan; Compose = $compose; Vars = $vars; Themed = $themed }
}

function Confirm-Plan($Plan, [string]$Intro) {
    <# Shows every change and asks. $false when there's nothing to do or the answer is no. #>
    if (-not $Plan.Lines.Count -and -not $Plan.Jellyfin) {
        $w = if ($Plan.Warnings.Count) { "`n`n" + ($Plan.Warnings -join "`n") } else { '' }
        [void](Show-AppMessage "Nothing needs changing: the files already say that.$w")
        return $false
    }
    $text = $Intro + "`n"
    if ($Plan.Lines.Count) { $text += "`n" + (($Plan.Lines | ForEach-Object { "$script:Dot $_" }) -join "`n") }
    if ($Plan.Jellyfin) { $text += "`n$script:Dot Jellyfin: custom CSS set to theme.park's $($Plan.Theme) (your other CSS is kept)" }
    if ($Plan.ComposeEdits) { $text += "`n`nThis changes $(Get-Plural $Plan.ComposeEdits 'line' 'lines') of your compose file." }
    if ($Plan.Warnings.Count) { $text += "`n`n" + ($Plan.Warnings -join "`n") }
    $text += "`n`nEvery file is backed up first; Undo last change puts it back."
    return (Show-AppMessage $text -YesText 'Make these changes' -NoText 'Cancel')
}

function Resolve-MasterRefusal($Plan) {
    <# The .env would go in a master folder: say so, and offer to change the Env_* templates instead. #>
    $folder = Split-Path -Parent $script:Stack.EnvPath
    $templates = @(Get-EnvTemplates $folder | ForEach-Object { Split-Path -Leaf $_ })
    return (Show-AppMessage "$folder has Env_* templates ($($templates -join ', ')) and no .env: it's a master folder, so a .env is never written there.`n`nIf you start your stack with a .env that is somewhere else, pick that one in Settings (.env file).`n`nOr change the theme in the templates instead? Then copy the right one to where you start your stack, and recreate the apps there." -YesText 'Change the Env_* files' -NoText 'Cancel')
}

function Invoke-Plan {
    <# Writes the plan in the background (backup first, then the files and Jellyfin), then offers to recreate. #>
    param($Plan, [switch]$Templates)
    $data = @{ Plan = $Plan; JellyfinUrl = $script:Settings.JellyfinUrl; JellyfinKey = (Unprotect-Secret $script:Settings.JellyfinKey) }
    Start-Work -Kind 'apply' -Status 'Backing up and writing...' -Data $data -Work {
        param($D, $Sync)
        $p = $D.Plan
        if ($p.Jellyfin) {
            $old = [string](Get-JellyfinBranding $D.JellyfinUrl $D.JellyfinKey).CustomCss
            $p.Jellyfin.Old = $old
            $p.Jellyfin.New = Set-CssBlock $old $p.Jellyfin.Block
        }
        $set = { param($css) Set-JellyfinCss $D.JellyfinUrl $D.JellyfinKey $css }
        $dir = Invoke-ChangePlan $p -SetCss $set
        foreach ($l in $p.Lines) { [void]$Sync.Log.Add("Changed: $l") }
        if ($p.Jellyfin) { [void]$Sync.Log.Add("Changed: Jellyfin's custom CSS ($($p.Theme))") }
        [void]$Sync.Log.Add("Backup: $dir")
        return $dir
    } -Then {
        param($R, $Err)
        if ($Err) { Set-Status "Couldn't finish: $Err" 'Bad'; [void](Show-AppMessage "That didn't finish:`n`n$Err`n`nWhatever was written before it stopped is in the backup, so Undo last change can put it back."); Read-Stack; return }
        Set-Status "Done. The backup is in $R." 'Good'
        $p = $script:LastPlan
        Read-Stack -NoState
        if ($script:LastTemplates) { Start-StateRead; [void](Show-AppMessage "The Env_* templates are changed. Copy the one for your system to where you start your stack, then recreate the apps there (docker compose up -d)."); return }
        if ($p.Recreate.Count) { if (-not (Request-Recreate @($p.Recreate) "The files are changed. The new theme takes effect when the containers are recreated.")) { Start-StateRead } }
        else {
            Start-StateRead
            if ($p.Jellyfin) { [void](Show-AppMessage "Jellyfin's custom CSS is set. Reload Jellyfin's page in your browser to see it.") }
        }
    }
    $script:LastPlan = $Plan
    $script:LastTemplates = [bool]$Templates
}

function Request-Recreate([string[]]$Services, [string]$Why) {
    <# Lists the containers, asks, then runs docker compose up -d --force-recreate for them, with the output in the box. #>
    $proj = $script:Settings.Project
    if (-not $proj) { [void](Show-AppMessage "$Why`n`nSet the project name in Settings (Detect) so they can be recreated from here, or run docker compose up -d yourself."); return $false }
    $dockerOn = $script:Settings.DockerHost
    # Safety first: never make new copies of the apps on a Docker that doesn't run them (such as this PC's
    # Docker Desktop for a stack that lives on a NAS). Checked here from what was last read, and again,
    # fresh, just before docker compose runs. Apps that Docker has no container for are left out: recreating
    # would start them, and they aren't running now.
    $hostOnly = if ($script:DemoMode) { @() } else { @(Get-HostOnlyPaths $script:Stack.Compose $script:Stack.Vars $Services) }
    $leftOut = ''
    if (-not $script:DemoMode) {
        $states = if ($script:StateResult) { $script:StateResult.States } else { $null }
        $pre = Test-RecreateSafe -Project $proj -Services $Services -States $states -DockerOn $dockerOn -HostOnlyPaths $hostOnly
        if ($pre.Refuse -and ($hostOnly.Count -and -not $dockerOn -or $null -ne $states)) {
            Set-Status 'Not recreated: see the message.' 'Warn'
            [void](Show-AppMessage "$Why`n`n$($pre.Refuse)")
            return $false
        }
        if (@($pre.Missing).Count -and $null -ne $states) {
            $Services = @($Services | Where-Object { $_ -notin @($pre.Missing) })
            $leftOut = "`n`nLeft out, because $(Get-DockerLabel $dockerOn) has no container for $(if (@($pre.Missing).Count -eq 1) { 'it' } else { 'them' }) (recreating would start $(if (@($pre.Missing).Count -eq 1) { 'it' } else { 'them' })): $(@($pre.Missing) -join ', '). Their files are changed, so they get the theme when you start them."
        }
    }
    $rc = Get-RecreateCommand -Project $proj -ComposePath $script:Stack.ComposePath -EnvPath $script:Stack.EnvPath -Services $Services -DockerOn $dockerOn -Maps (ConvertFrom-PathMapText $script:Settings.PathMap)
    if ($rc.Error -and -not $script:DemoMode) { Set-Status 'Not recreated: see the message.' 'Warn'; [void](Show-AppMessage "$Why`n`n$($rc.Error)"); return $false }
    $cmd = $rc.Display
    if (-not (Show-AppMessage "$Why`n`nRecreate $(Get-Plural $Services.Count 'container' 'containers') on $(Get-DockerLabel $dockerOn) now?`n`n$script:Dot $($Services -join "`n$script:Dot ")$leftOut`n`nEach one stops for a moment while it's made again; its settings and data are kept. This runs:`n$cmd" -YesText 'Recreate now' -NoText 'Not now')) {
        Set-Status 'Not recreated. The change takes effect when you recreate them (docker compose up -d).'
        return $false
    }
    $data = @{ Exe = $rc.Exe; Args = $rc.Args; Project = $proj; Services = $Services; DockerOn = $dockerOn; HostOnly = $hostOnly }
    Add-LogLine "> $cmd"
    Start-Work -Kind 'recreate' -Status "Recreating $(Get-Plural $Services.Count 'container' 'containers')..." -Data $data -Work {
        param($D, $Sync)
        Assert-SafeProject $D.Project
        if (-not $script:DemoMode) {
            $check = Test-RecreateSafe -Project $D.Project -Services $D.Services -States (Get-ContainerStates $D.Project) -DockerOn $D.DockerOn -HostOnlyPaths $D.HostOnly
            if ($check.Refuse) { Write-AppLog $check.Refuse; throw $check.Refuse }
            if (@($check.Missing).Count) { $m = "Nothing was recreated: $(Get-DockerLabel $D.DockerOn) no longer has $(@($check.Missing) -join ', ') (it changed since the list was read). Read again (F5) and try again."; Write-AppLog $m; throw $m }
        }
        if ($script:DemoMode) {
            foreach ($s in $D.Services) { Start-Sleep -Milliseconds 350; [void]$Sync.Log.Add(" Container $s  Recreate"); Start-Sleep -Milliseconds 250; [void]$Sync.Log.Add(" Container $s  Started") }
            [void]$Sync.Log.Add('(The demo only pretends: no real container was touched.)')
            return 0
        }
        $exe = (Get-Command $D.Exe -ErrorAction SilentlyContinue).Source
        if (-not $exe) { throw $(if ($D.Exe -eq 'ssh') { "There's no ssh command on this PC (Windows: Settings > System > Optional features > OpenSSH Client)." } else { "Docker isn't installed on this PC (no docker command)." }) }
        $ErrorActionPreference = 'Continue'
        & $exe @($D.Args) 2>&1 | ForEach-Object { [void]$Sync.Log.Add(([string]$_).TrimEnd()) }
        $code = $LASTEXITCODE
        Write-AppLog "Recreated $($D.Services -join ', ') in $($D.Project): exit code $code"
        return $code
    } -Then {
        param($R, $Err)
        if ($Err) {
            Add-LogLine "Error: $Err"
            if ($Err -like 'Nothing was recreated*') { Set-Status 'Not recreated: see the message.' 'Warn'; [void](Show-AppMessage $Err) } else { Set-Status "Couldn't recreate: $Err" 'Bad' }
            return
        }
        if ($R -ne 0) { Set-Status "docker compose stopped with an error (exit code $R). See the output box." 'Bad'; Start-StateRead; return }
        Set-Status 'Recreated. Reload each app''s page in your browser to see the theme.' 'Good'
        Start-StateRead
    }
    return $true
}

function Invoke-Apply {
    $t = Get-ThemeInfo $script:Pick
    $rows = @($script:Rows | Where-Object Ticked)
    if (-not $t -or -not $rows.Count) { return }
    $sp = New-StackPlan "$($t.Name) for $(($rows | ForEach-Object { $_.Name }) -join ', ')"
    $names = @($rows | Where-Object { -not $_.IsJellyfin } | ForEach-Object { $_.Name })
    $targets = @($sp.Themed | Where-Object { $_.Name -in $names })
    $templates = $false
    if ($targets.Count) {
        Add-ThemeChanges -Plan $sp.Plan -Compose $sp.Compose -Vars $sp.Vars -Services $targets -Theme $t.Id -Community $t.Community -EnvPath $script:Stack.EnvPath -AllServices $sp.Themed
        if ($sp.Plan.Error -eq 'master') {
            if (-not (Resolve-MasterRefusal $sp.Plan)) { return }
            $sp = New-StackPlan "$($t.Name) for $($names -join ', ') (Env_* templates)"
            $targets = @($sp.Themed | Where-Object { $_.Name -in $names })
            Add-ThemeChanges -Plan $sp.Plan -Compose $sp.Compose -Vars $sp.Vars -Services $targets -Theme $t.Id -Community $t.Community -EnvPath $script:Stack.EnvPath -UseTemplates -AllServices $sp.Themed
            $templates = $true
        }
        if ($sp.Plan.Error) { [void](Show-AppMessage $sp.Plan.Error); return }
    }
    $sp.Plan.Theme = $t.Id
    if (@($rows | Where-Object IsJellyfin).Count) { $sp.Plan.Jellyfin = [pscustomobject]@{ Url = $script:Settings.JellyfinUrl; Block = (Get-JellyfinThemeCss $t.Id $t.Community); Old = ''; New = '' } }
    if (-not (Confirm-Plan $sp.Plan "Set $($t.Name) for $(Get-Plural $rows.Count 'app' 'apps'). These changes will be made:")) { return }
    Invoke-Plan $sp.Plan -Templates:$templates
}

function Invoke-OwnTheme {
    $t = Get-ThemeInfo $script:Pick
    $row = $script:UI.LstApps.SelectedItem
    if (-not $t -or -not $row) { return }
    if ($row.IsJellyfin) {
        $sp = New-StackPlan "$($t.Name) for Jellyfin"
        $sp.Plan.Theme = $t.Id
        $sp.Plan.Jellyfin = [pscustomobject]@{ Url = $script:Settings.JellyfinUrl; Block = (Get-JellyfinThemeCss $t.Id $t.Community); Old = ''; New = '' }
        if (-not (Confirm-Plan $sp.Plan "Set $($t.Name) for Jellyfin only:")) { return }
        Invoke-Plan $sp.Plan; return
    }
    $sp = New-StackPlan "Own theme $($t.Name) for $($row.Name)"
    $target = @($sp.Themed | Where-Object Name -eq $row.Name)
    Add-ThemeChanges -Plan $sp.Plan -Compose $sp.Compose -Vars $sp.Vars -Services $target -Theme $t.Id -Community $t.Community -EnvPath $script:Stack.EnvPath -OwnTheme
    $templates = $false
    if ($sp.Plan.Error -eq 'master') {
        if (-not (Resolve-MasterRefusal $sp.Plan)) { return }
        $sp = New-StackPlan "Own theme $($t.Name) for $($row.Name) (Env_* templates)"
        Add-ThemeChanges -Plan $sp.Plan -Compose $sp.Compose -Vars $sp.Vars -Services @($sp.Themed | Where-Object Name -eq $row.Name) -Theme $t.Id -Community $t.Community -EnvPath $script:Stack.EnvPath -OwnTheme -UseTemplates
        $templates = $true
    }
    if ($sp.Plan.Error) { [void](Show-AppMessage $sp.Plan.Error); return }
    if (-not (Confirm-Plan $sp.Plan "Give $($row.Name) a theme of its own, $($t.Name). The other apps keep theirs. These changes will be made:")) { return }
    Invoke-Plan $sp.Plan -Templates:$templates
}

function Invoke-SharedAgain {
    $row = $script:UI.LstApps.SelectedItem
    if (-not $row -or $row.IsJellyfin) { return }
    $sp = New-StackPlan "$($row.Name) back to the shared theme"
    $target = @($sp.Themed | Where-Object Name -eq $row.Name)
    Add-SharedAgainChanges -Plan $sp.Plan -Services $target -EnvPath $script:Stack.EnvPath
    $templates = $false
    if ($sp.Plan.Error -eq 'master') {
        if (-not (Resolve-MasterRefusal $sp.Plan)) { return }
        $sp = New-StackPlan "$($row.Name) back to the shared theme (Env_* templates)"
        Add-SharedAgainChanges -Plan $sp.Plan -Services @($sp.Themed | Where-Object Name -eq $row.Name) -EnvPath $script:Stack.EnvPath -UseTemplates
        $templates = $true
    }
    if (-not (Confirm-Plan $sp.Plan "$($row.Name) follows the shared theme again. These changes will be made:")) { return }
    Invoke-Plan $sp.Plan -Templates:$templates
}

function Invoke-SaveAddons {
    $row = $script:UI.LstApps.SelectedItem
    if (-not $row -or $row.IsJellyfin) { return }
    $picked = @($script:UI.PanelAddons.Children | Where-Object { $_.IsChecked } | ForEach-Object { [string]$_.Tag })
    # Keep add-ons theme.park doesn't list (yours, or older ones): only the listed ones are switched.
    $known = @($script:UI.PanelAddons.Children | ForEach-Object { [string]$_.Tag })
    $keep = @($row.Target.Addons | Where-Object { $_ -notin $known })
    $sp = New-StackPlan "Add-ons for $($row.Name)"
    $target = $sp.Themed | Where-Object Name -eq $row.Name | Select-Object -First 1
    Add-AddonChanges -Plan $sp.Plan -Compose $sp.Compose -Vars $sp.Vars -Target $target -Addons @($keep + $picked) -EnvPath $script:Stack.EnvPath
    if ($sp.Plan.Error -eq 'master') {
        if (-not (Resolve-MasterRefusal $sp.Plan)) { return }
        $sp = New-StackPlan "Add-ons for $($row.Name) (Env_* templates)"
        Add-AddonChanges -Plan $sp.Plan -Compose $sp.Compose -Vars $sp.Vars -Target ($sp.Themed | Where-Object Name -eq $row.Name | Select-Object -First 1) -Addons @($keep + $picked) -EnvPath $script:Stack.EnvPath -UseTemplates
    }
    if (-not (Confirm-Plan $sp.Plan "Set $($row.Name)'s add-ons to: $(if ($picked.Count -or $keep.Count) { ($keep + $picked) -join ', ' } else { 'none' }). These changes will be made:")) { return }
    Invoke-Plan $sp.Plan
}

function Invoke-UpdateScripts {
    $rows = @($script:Rows | Where-Object { $_.ScriptState -eq 'newer' })
    if (-not $rows.Count -or -not $script:StateResult) { return }
    $plan = New-ChangePlan "Newest theme.park scripts for $(($rows | ForEach-Object { $_.Name }) -join ', ')"
    foreach ($r in $rows) {
        $s = $script:StateResult.Scripts[$r.Name]
        if (-not $s.Path -or -not $s.Latest) { continue }
        $plan.Binary[$s.Path] = $s.Latest
        Add-PlanLine $plan "$($r.Name): $($s.Path) replaced by theme.park's newest $($r.App) script"
        if (-not $plan.Recreate.Contains($r.Name)) { $plan.Recreate.Add($r.Name) }
    }
    if (-not (Confirm-Plan $plan 'Fetch theme.park''s newest hotio scripts. These files will be replaced (the old ones are backed up first):')) { return }
    Invoke-Plan $plan
}

function Invoke-Latest {
    $names = @($script:Rows | Where-Object { $_.Ticked -and -not $_.IsJellyfin } | ForEach-Object { $_.Name })
    if (-not $names.Count -or -not $script:Stack) { return }
    [void](Request-Recreate $names "Recreating gets theme.park's newest files: linuxserver mods download the newest theme.park mod when the container starts, and hotio containers run their 98-themepark script again (Update scripts first if any say Script update available).")
}

function Invoke-Undo {
    $last = Get-LastChange
    if (-not $last) { [void](Show-AppMessage 'There''s nothing to undo.'); return }
    $m = $last.Manifest
    $when = try { ([datetime]$m.When).ToString('d MMM yyyy HH:mm') } catch { $m.When }
    $lines = @($m.Files | ForEach-Object { "$script:Dot $($_.Path)$(if (-not $_.Existed) { ' (taken away: the change made it)' })" })
    if ($m.Jellyfin) { $lines += "$script:Dot Jellyfin's custom CSS" }
    if (-not (Show-AppMessage "Undo ""$($m.Title)"" ($when)? These are put back as they were:`n`n$($lines -join "`n")" -YesText 'Undo' -NoText 'Cancel')) { return }
    $data = @{ Last = $last; JellyfinUrl = $script:Settings.JellyfinUrl; JellyfinKey = (Unprotect-Secret $script:Settings.JellyfinKey) }
    $script:UndoRecreate = @($m.Recreate | Where-Object { $_ })
    Start-Work -Kind 'undo' -Status 'Putting things back...' -Data $data -Work {
        param($D, $Sync)
        $set = { param($css) Set-JellyfinCss $D.JellyfinUrl $D.JellyfinKey $css }
        $done = Undo-Change $D.Last -SetCss $set
        foreach ($l in $done) { [void]$Sync.Log.Add("Undo: $l") }
        return $done.Count
    } -Then {
        param($R, $Err)
        if ($Err) { Set-Status "Couldn't undo everything: $Err" 'Bad'; [void](Show-AppMessage "Undo didn't finish:`n`n$Err"); Read-Stack; return }
        Set-Status "Put back $(Get-Plural $R 'thing' 'things')." 'Good'
        Read-Stack -NoState
        $started = $false
        if ($script:UndoRecreate.Count -and $script:Stack -and -not $script:Stack.Master) { $started = Request-Recreate $script:UndoRecreate 'The files are put back. The old theme takes effect when the containers are recreated.' }
        if (-not $started) { Start-StateRead }
    }
}

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    if ($script:DemoMode) { Initialize-Demo }
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion$(if ($script:DemoMode) { ' (demo: a made-up stack)' })"   # name and version, so the title bar always shows which build is running
    $ui = @{}
    foreach ($n in 'BtnRead', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'ImgLogo', 'TxtSub', 'TxtStack', 'BtnAll', 'BtnNone', 'BtnOwn', 'BtnShared', 'BtnScripts', 'TxtScriptsButton', 'BtnLatest',
                   'LstApps', 'PanelEmpty', 'TxtEmpty', 'BtnEmpty', 'BtnCheck', 'TxtChecked', 'TxtSearch', 'TxtSearchHint', 'BtnClearSearch', 'CmbShow', 'ScrGallery', 'PanelThemes',
                   'PreviewHost', 'TxtPickName', 'TxtPickNote', 'TxtAddonHead', 'TxtAddonNote', 'PanelAddons', 'BtnAddons', 'BtnApply', 'TxtApply', 'BtnUndo', 'BtnClearLog', 'TxtLog',
                   'PanelBusy', 'BarBusy', 'TxtStatus') {
        $ui[$n] = $window.FindName($n)
        if (-not $ui[$n]) { throw "The window has no $n." }
    }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Container-Theme-Picker.png'
    $ui.LstApps.ItemsSource = $script:Rows

    # Where the window was last (kept on screen).
    if ($script:Settings.Window -match '^(-?\d+),(-?\d+),(\d+),(\d+),([01])(,2)?$') {
        $l = [double]$Matches[1]; $t = [double]$Matches[2]; $wd = [double]$Matches[3]; $ht = [double]$Matches[4]
        if (-not $Matches[6]) { $wd = [Math]::Max($wd, $window.Width); $ht = [Math]::Max($ht, $window.Height) }   # saved before the bigger window: grow once
        $l = [Math]::Max([Windows.SystemParameters]::VirtualScreenLeft, [Math]::Min($l, [Windows.SystemParameters]::VirtualScreenLeft + [Windows.SystemParameters]::VirtualScreenWidth - $wd))
        $t = [Math]::Max([Windows.SystemParameters]::VirtualScreenTop, [Math]::Min($t, [Windows.SystemParameters]::VirtualScreenTop + [Windows.SystemParameters]::VirtualScreenHeight - $ht))
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        $vw = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        if ($wd -ge $window.MinWidth -and $ht -ge $window.MinHeight -and $l + 100 -lt $vl + $vw -and $t + 50 -lt $vt + $vh -and $l + $wd -gt $vl + 100 -and $t -ge $vt - 10) {
            $window.WindowStartupLocation = 'Manual'
            $window.Left = $l; $window.Top = $t; $window.Width = [Math]::Min($wd, $vw); $window.Height = [Math]::Min($ht, $vh)
            if ($Matches[5] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }

    # Search with its Clear button, and Show.
    $ui.TxtSearch.Add_TextChanged({
            $has = [bool]$ui.TxtSearch.Text
            $ui.TxtSearchHint.Visibility = $(if ($has) { 'Collapsed' } else { 'Visible' })
            $ui.BtnClearSearch.IsEnabled = $has
            Invoke-Safely { Update-Gallery }
        })
    $ui.TxtSearch.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape' -and $s.Text) { $s.Clear(); $e.Handled = $true } })
    $ui.BtnClearSearch.Add_Click({ $ui.TxtSearch.Clear(); [void]$ui.TxtSearch.Focus() })
    $ui.CmbShow.Add_SelectionChanged({ if ($script:Started) { Invoke-Safely { Update-Gallery } } })

    # The app list.
    $ui.LstApps.AddHandler([Windows.Controls.Primitives.ToggleButton]::ClickEvent, [Windows.RoutedEventHandler] {
            Invoke-Safely {
                $script:Settings.Unticked = @($script:Rows | Where-Object { -not $_.Ticked } | ForEach-Object { if ($_.IsJellyfin) { '#jellyfin' } else { $_.Name } })
                Save-AppSetting
                Update-Buttons
            }
        })
    $ui.LstApps.Add_SelectionChanged({ if ($script:Started) { Invoke-Safely { Update-Preview; Update-Buttons } } })
    $ui.BtnAll.Add_Click({ Invoke-Safely { foreach ($r in $script:Rows) { $r.Ticked = $true }; $script:Settings.Unticked = @(); Save-AppSetting; Update-Buttons } })
    $ui.BtnNone.Add_Click({ Invoke-Safely { foreach ($r in $script:Rows) { $r.Ticked = $false }; $script:Settings.Unticked = @($script:Rows | ForEach-Object { if ($_.IsJellyfin) { '#jellyfin' } else { $_.Name } }); Save-AppSetting; Update-Buttons } })
    $ui.BtnOwn.Add_Click({ Invoke-Safely { Invoke-OwnTheme } })
    $ui.BtnShared.Add_Click({ Invoke-Safely { Invoke-SharedAgain } })
    $ui.BtnScripts.Add_Click({ Invoke-Safely { Invoke-UpdateScripts } })
    $ui.BtnLatest.Add_Click({ Invoke-Safely { Invoke-Latest } })
    $ui.BtnAddons.Add_Click({ Invoke-Safely { Invoke-SaveAddons } })
    $ui.BtnApply.Add_Click({ Invoke-Safely { Invoke-Apply } })
    $ui.BtnUndo.Add_Click({ Invoke-Safely { Invoke-Undo } })
    $ui.BtnClearLog.Add_Click({ $ui.TxtLog.Clear() })
    $ui.BtnCheck.Add_Click({ Invoke-Safely { Start-ThemeCheck } })

    # Top buttons.
    $ui.BtnRead.Add_Click({ Invoke-Safely { Read-Stack } })
    $ui.BtnSettings.Add_Click({ Invoke-Safely { if (Show-Settings) { Read-Stack } } })
    $ui.BtnEmpty.Add_Click({ Invoke-Safely { if (Show-Settings) { Read-Stack } } })
    $ui.BtnHelp.Add_Click({ Invoke-Safely { Show-Help } })
    $ui.BtnAbout.Add_Click({ Invoke-Safely { Show-About -Owner $window } })

    $window.Add_PreviewKeyDown({
            param($s, $e)
            $ctrl = [Windows.Input.Keyboard]::Modifiers -eq 'Control'
            if ($e.Key -eq 'F1') { $e.Handled = $true; Invoke-Safely { Show-Help } }
            elseif ($e.Key -eq 'F5') { $e.Handled = $true; if (-not (Test-Busy)) { Invoke-Safely { Read-Stack } } }
            elseif ($ctrl -and $e.Key -eq 'F') { $e.Handled = $true; [void]$ui.TxtSearch.Focus(); $ui.TxtSearch.SelectAll() }
        })

    # Background work is checked five times a second.
    $script:Timer = New-Object Windows.Threading.DispatcherTimer
    $script:Timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $script:Timer.Add_Tick({ Invoke-Safely { Watch-Work } })

    $window.Add_ContentRendered({
            Invoke-Safely {
                $script:Started = $true
                $script:Timer.Start()
                # The cached themes first (so the window fills at once), then a fresh check, then the stack.
                $script:Catalogue = Read-CachedCatalogue
                if (-not $script:Catalogue) { $script:Catalogue = Get-BuiltInCatalogue }
                Update-Gallery -Rebuild
                $first = @($script:Rows)
                Read-Stack
                if ($first.Count -eq 0 -and $script:Rows.Count) {
                    $id = ($script:Rows[0].Theme -replace '\s+\(own\)$', '')
                    if (Get-ThemeInfo $id) { $script:Pick = $id }
                }
                Update-Preview
                $script:PendingThemeCheck = $true
            }
        })
    $window.Add_Closing({
            param($s, $e)
            if ((Test-Busy) -and $script:Job.Kind -in 'apply', 'undo', 'recreate') {
                if (-not (Show-AppMessage 'Something is still being changed. Close anyway? It carries on until it finishes, but you won''t see how it went.' -YesText 'Close anyway' -NoText 'Keep it open')) { $e.Cancel = $true; return }
            }
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0 -and -not [double]::IsInfinity($b.Width)) {
                $script:Settings.Window = '{0},{1},{2},{3},{4},2' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
            $script:Timer.Stop()
        })
    # After the first read of Docker is done, check theme.park (one background job at a time).
    $script:StartTimer = New-Object Windows.Threading.DispatcherTimer
    $script:StartTimer.Interval = [TimeSpan]::FromMilliseconds(300)
    $script:StartTimer.Add_Tick({
            if ($script:PendingThemeCheck -and -not (Test-Busy)) {
                $script:PendingThemeCheck = $false; $this.Stop()
                Invoke-Safely { Start-ThemeCheck -ThenState }
            }
        })
    $script:StartTimer.Start()
    if ($env:CTP_SELFTEST -and (Test-Path -LiteralPath $env:CTP_SELFTEST)) { . $env:CTP_SELFTEST }   # tests only (tools\Test-Start.ps1, not in the release)
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir$(if ($script:DemoMode) { ' (demo)' })"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void](Show-AppMessage "$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath" -Owner $null)
    exit 1
}
