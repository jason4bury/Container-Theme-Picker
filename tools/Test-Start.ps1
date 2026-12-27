<#
.SYNOPSIS
    Start test for Container Theme Picker: starts the app with its made-up stack (-Demo) and lets
    tools\Test-StartHook.ps1 drive it, then prints the results.

.DESCRIPTION
    Uses a fresh folder in %TEMP% for the settings and the made-up stack (CTP_DATA_DIR, which also puts the
    app in test mode: writes only inside %TEMP%, a pretend Docker and Jellyfin, and questions answered "yes").
    Your own settings, compose files, containers and Jellyfin are never touched. It reads theme.park's theme
    list and colours (read only). Screenshots of each window go to -Shots if given.

.EXAMPLE
    .\tools\Test-Start.ps1 -Shots "$env:TEMP\ctp-shots" -Look Light

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param([string]$Shots, [ValidateSet('Light', 'Dark', '')][string]$Look = '', [int]$TimeoutSec = 300)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$data = Join-Path $env:TEMP "ctp-start-test-$PID"
if (Test-Path -LiteralPath $data) { Remove-Item -LiteralPath $data -Recurse -Force }
New-Item -ItemType Directory -Path $data | Out-Null
$out = Join-Path $data 'results.txt'
if ($Shots -and -not (Test-Path -LiteralPath $Shots)) { New-Item -ItemType Directory -Path $Shots | Out-Null }

$env:CTP_DATA_DIR = $data
$env:CTP_SELFTEST = Join-Path $root 'tools\Test-StartHook.ps1'
$env:CTP_TEST_OUT = $out
$env:CTP_TEST_SHOTS = $Shots
$env:CTP_AUTO_ANSWER = 'yes'
$env:CTP_LOOK = $Look
try {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $p = Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$(Join-Path $root 'src\Container-Theme-Picker.ps1')`"", '-Demo') -PassThru
    if (-not $p.WaitForExit($TimeoutSec * 1000)) { $p.Kill(); Write-Output "FAIL  the app didn't finish within $TimeoutSec seconds" }
} finally {
    foreach ($v in 'CTP_DATA_DIR', 'CTP_SELFTEST', 'CTP_TEST_OUT', 'CTP_TEST_SHOTS', 'CTP_AUTO_ANSWER', 'CTP_LOOK') { Remove-Item "env:$v" -ErrorAction SilentlyContinue }
}
$lines = if (Test-Path -LiteralPath $out) { @(Get-Content -LiteralPath $out -Encoding UTF8) } else { @('FAIL  no results were written') }
$lines
$log = Join-Path $data 'Container Theme Picker.log'
$errs = if (Test-Path -LiteralPath $log) { @(Get-Content -LiteralPath $log | Where-Object { $_ -match 'Error:|Failed ' }) } else { @() }
if ($errs) { 'Log errors:'; $errs }
$bad = @($lines | Where-Object { $_ -like 'FAIL*' }).Count + $errs.Count
if ($lines -notcontains 'DONE') { $bad++ }
"$(@($lines | Where-Object { $_ -like 'PASS*' }).Count) passed, $bad failed"
Remove-Item -LiteralPath $data -Recurse -Force -ErrorAction SilentlyContinue
if ($bad) { exit 1 }
