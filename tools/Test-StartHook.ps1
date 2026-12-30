<#
    Dot-sourced by the app when CTP_SELFTEST points here (tools\Test-Start.ps1 sets it). It drives the window
    with the made-up stack (-Demo): the list, the gallery, search and Clear, Show, Apply and recreate (pretend
    Docker), an own theme, back to the shared theme, a community theme, add-ons, Update scripts, Undo, the
    master-folder rule, Settings (Clear, Save stays open), Help and About, with screenshots of each.
    Results go to CTP_TEST_OUT. Not part of the release.
#>
$script:T = @{ Step = 0; Out = $env:CTP_TEST_OUT; Shots = $env:CTP_TEST_SHOTS; Busy = $false; Wait = 0 }

function Write-TestLine([string]$Line) { Add-Content -LiteralPath $script:T.Out -Value $Line -Encoding UTF8 }
function Assert-Test([string]$Name, [bool]$Ok, [string]$Got = '') { Write-TestLine $(if ($Ok) { "PASS  $Name" } else { "FAIL  $Name $(if ($Got) { "(got: $Got)" })" }) }

function Save-Shot([Windows.Window]$W, [string]$Name) {
    if (-not $script:T.Shots) { return }
    $W.UpdateLayout()
    $dpi = 2.0
    $mg = $W.Content.Margin    # the picture takes in the content's margin too, or a dialog is cut at the right and bottom
    $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int](($W.Content.ActualWidth + $mg.Left + $mg.Right) * $dpi)), ([int](($W.Content.ActualHeight + $mg.Top + $mg.Bottom) * $dpi)), (96 * $dpi), (96 * $dpi), ([Windows.Media.PixelFormats]::Pbgra32)
    $dv = New-Object Windows.Media.DrawingVisual
    $dc = $dv.RenderOpen()
    $dc.DrawRectangle($W.Background, $null, (New-Object Windows.Rect 0, 0, $W.ActualWidth, $W.ActualHeight))
    $dc.Close()
    $rtb.Render($dv)
    $rtb.Render($W.Content)
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create((Join-Path $script:T.Shots "$Name.png"))
    try { $enc.Save($fs) } finally { $fs.Close() }
}

function Invoke-Click($Button) { $Button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
function Test-Idle { return [bool]($script:Started -and -not (Test-Busy) -and -not $script:PendingThemeCheck -and -not $script:StartTimer.IsEnabled -and $script:StateResult -and -not $script:AfterThemes) }
function Get-Row([string]$Name) { return @($script:Rows | Where-Object Name -eq $Name)[0] }
function Get-EnvText { return [IO.File]::ReadAllText((Get-EnvPath)) }
function Get-ComposeText { return [IO.File]::ReadAllText($script:Settings.ComposeFile) }
function Select-Row([string]$Name) { $script:UI.LstApps.SelectedItem = (Get-Row $Name) }

# Dialogs (Settings, Help, About, messages) are shot and closed by this timer; their own hooks do the rest.
$script:Closer = New-Object Windows.Threading.DispatcherTimer
$script:Closer.Interval = [TimeSpan]::FromMilliseconds(700)
$script:Closer.Add_Tick({
        foreach ($w in @($script:Window.OwnedWindows)) {
            if (-not $w.IsVisible -or $w.Tag -eq 'test-keep') { continue }
            if (-not $w.Tag) { $w.Tag = 'seen'; continue }
            $name = ($w.Title -replace '[^A-Za-z]+', '-').Trim('-').ToLowerInvariant()
            Save-Shot $w $name
            Write-TestLine "OPENED  $($w.Title)"
            $w.Close()
        }
    })
$script:Closer.Start()

$script:TestSettingsHook = {
    param($w, $f)
    $w.Tag = 'test-keep'
    $script:SetF = $f
    $w.Add_ContentRendered({
            $f = $script:SetF
            Assert-Test 'Settings: compose file filled in' ($f.TxtCompose.Text -like '*docker-compose.yml')
            $old = $f.TxtProject.Text
            Invoke-Click $f.ClrProject
            Assert-Test 'Settings: Clear empties the project box' ($f.TxtProject.Text -eq '')
            Invoke-Click $f.BtnDetect
            Assert-Test 'Settings: Detect finds the (pretend) project' ($f.TxtProject.Text -eq $old) $f.TxtProject.Text
            Assert-Test 'Settings: Docker on starts blank (this PC) in the demo' ($f.TxtDocker.Text -eq '' -and $f.HintDocker.Visibility -eq 'Visible' -and -not $f.ClrDocker.IsEnabled)
            Invoke-Click $f.BtnTestDocker
            Assert-Test 'Settings: Test Docker answers' ($f.TxtDockerNote.Text -like "this PC's Docker answered*") $f.TxtDockerNote.Text
            $f.TxtPathMap.Text = '/volume1/homes/me = C:\Temp'
            Assert-Test 'Settings: NAS paths box takes text, Clear on' ($f.ClrPathMap.IsEnabled -and $f.HintPathMap.Visibility -eq 'Collapsed')
            Invoke-Click $f.ClrPathMap
            Assert-Test 'Settings: NAS paths Clear empties it' ($f.TxtPathMap.Text -eq '')
            Invoke-Click $f.BtnTestJf
            Assert-Test 'Settings: Test Jellyfin answers' ($f.TxtTestJf.Text -like 'Jellyfin answered*') $f.TxtTestJf.Text
            Invoke-Click $f.BtnSave
            Assert-Test 'Settings: Save says Saved and stays open' ($f.TxtSaved.Text -like 'Saved*' -and $f.Window.IsVisible) $f.TxtSaved.Text
            Save-Shot $f.Window 'settings'
            $f.Window.Close()
        })
}
$script:TestHelpHook = {
    param($w, $st)
    $w.Tag = 'test-keep'
    $script:HelpSt = $st
    $w.Add_ContentRendered({
            $st = $script:HelpSt
            Assert-Test 'Help: has its pages' ($st.Buttons.Count -ge 8) $st.Buttons.Count
            $text = $script:HelpText
            $missing = @()
            foreach ($b in 'Read again', 'Settings', 'Help', 'About', 'Select all', 'Unselect all', 'Own theme for this app', 'Back to the shared theme', 'Update scripts', 'Recreate to get the latest',
                           'Check for new themes', 'Clear', 'Save add-ons', 'Apply', 'Undo last change', 'Browse', 'Detect', 'Test', 'Save', 'Close') { if ($text -notmatch [regex]::Escape($b)) { $missing += $b } }
            Assert-Test 'Help names every button' ($missing.Count -eq 0) ($missing -join ', ')
            & $st.Show $st 'Themes'
            Save-Shot $st.Window 'help'
            $st.Window.Close()
        })
}

$script:TestTimer = New-Object Windows.Threading.DispatcherTimer
$script:TestTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:TestTimer.Add_Tick({
        if ($script:T.Busy) { return }
        $script:T.Busy = $true
        try {
            $ui = $script:UI
            $script:T.Wait++
            if ($script:T.Wait -gt 400) { Write-TestLine "FAIL  step $($script:T.Step) never got idle"; $script:T.Step = 99 }
            if (-not (Test-Idle) -and $script:T.Step -lt 99) { return }
            $script:T.Wait = 0
            switch ($script:T.Step) {
                0 {
                    Assert-Test 'title bar shows the version' ($script:Window.Title -like "Container Theme Picker v$($script:AppVersion)*") $script:Window.Title
                    Assert-Test 'window icon has every size' ($script:Window.Icon.Decoder.Frames.Count -ge 8) $script:Window.Icon.Decoder.Frames.Count
                    Assert-Test 'themes came from GitHub' ($script:Catalogue.Source -like 'https://raw.githubusercontent.com/*') $script:Catalogue.Source
                    Assert-Test 'gallery has every theme' ($ui.PanelThemes.Children.Count -eq $script:Catalogue.Themes.Count -and $script:Catalogue.Themes.Count -ge 30) $ui.PanelThemes.Children.Count
                    Assert-Test 'checked line says when' ($ui.TxtChecked.Text -like 'Themes checked *') $ui.TxtChecked.Text
                    Assert-Test 'list: 6 themed apps + Jellyfin (whoami left out)' ($script:Rows.Count -eq 7) (($script:Rows | ForEach-Object { $_.Name }) -join ',')
                    Assert-Test 'radarr nord, sonarr own dracula' ((Get-Row 'radarr').Theme -eq 'nord' -and (Get-Row 'sonarr').Theme -eq 'dracula  (own)') "$((Get-Row 'radarr').Theme) / $((Get-Row 'sonarr').Theme)"
                    Assert-Test 'how: hotio and linuxserver mod' ((Get-Row 'radarr').How -eq 'hotio script' -and (Get-Row 'lidarr').How -eq 'linuxserver mod')
                    Assert-Test 'running from (pretend) Docker' ((Get-Row 'radarr').Running -eq 'Running' -and (Get-Row 'tautulli').Running -eq 'Exited' -and (Get-Row 'radarr').RunTip -like '*says the container is running.') "$((Get-Row 'radarr').Running) / status: $($ui.TxtStatus.Text)"
                    Assert-Test 'Jellyfin row: no theme yet' ((Get-Row 'Jellyfin').Theme -eq 'none') (Get-Row 'Jellyfin').Theme
                    Assert-Test 'hotio scripts: newer version (the demo ones are old)' ((Get-Row 'radarr').Script -eq 'Script update available') (Get-Row 'radarr').Script
                    Assert-Test 'a theme is picked to start with' ($script:Pick -eq 'nord') $script:Pick
                    Save-Shot $script:Window 'main-window'
                    $ui.TxtSearch.Text = 'catppuccin'
                    Invoke-Safely { Update-Gallery }
                    $vis = @($ui.PanelThemes.Children | Where-Object { $_.Visibility -eq 'Visible' })
                    Assert-Test 'search: only catppuccin themes' ($vis.Count -eq 4 -and -not @($vis | Where-Object { $_.Tag -notlike 'catppuccin*' }).Count) $vis.Count
                    Invoke-Click $ui.BtnClearSearch
                    Assert-Test 'Clear empties the search' ($ui.TxtSearch.Text -eq '' -and @($ui.PanelThemes.Children | Where-Object { $_.Visibility -eq 'Visible' }).Count -eq $script:Catalogue.Themes.Count)
                    $ui.CmbShow.SelectedIndex = 2
                    Assert-Test 'Show: community themes only' (-not @($ui.PanelThemes.Children | Where-Object { $_.Visibility -eq 'Visible' -and -not (Get-ThemeInfo $_.Tag).Community }).Count)
                    $ui.CmbShow.SelectedIndex = 0
                    $card = @($ui.PanelThemes.Children | Where-Object Tag -eq 'dracula')[0]
                    Invoke-Click $card
                    Assert-Test 'clicking a card picks it' ($script:Pick -eq 'dracula' -and $ui.TxtPickName.Text -eq 'Dracula')
                    Assert-Test 'apply button says what it does' ($ui.TxtApply.Text -eq 'Apply Dracula to 7 apps') $ui.TxtApply.Text
                    Save-Shot $script:Window 'gallery-dracula'
                    (Get-Row 'tautulli').Ticked = $false
                    $script:Settings.Unticked = @('tautulli'); Save-AppSetting
                    Invoke-Click $ui.BtnApply
                    $script:T.Step = 1
                }
                1 {
                    $env = Get-EnvText
                    Assert-Test 'apply: THEME=dracula in .env' ($env -match '(?m)^THEME=dracula$') $env
                    Assert-Test 'apply: sonarr keeps its own variable, set to dracula' ($env -match '(?m)^THEME_SONARR=dracula$')
                    Assert-Test 'apply: Jellyfin CSS has the block, own CSS kept' ([IO.File]::ReadAllText((Join-Path $script:DataDir 'demo-jellyfin.css')) -match 'theme-options/dracula\.css' -and [IO.File]::ReadAllText((Join-Path $script:DataDir 'demo-jellyfin.css')) -match 'skinHeader')
                    Assert-Test 'apply: recreated (pretend) and shown in the box' ($ui.TxtLog.Text -match 'Container radarr  Started' -and $ui.TxtLog.Text -notmatch 'Container tautulli')
                    Assert-Test 'apply: a backup was made' ([bool](Get-LastChange))
                    Assert-Test 'list read again: radarr dracula' ((Get-Row 'radarr').Theme -eq 'dracula')
                    Select-Row 'lidarr'
                    Select-Theme 'hotpink'
                    Invoke-Click $ui.BtnOwn
                    $script:T.Step = 2
                }
                2 {
                    Assert-Test 'own theme: compose line changed' ((Get-ComposeText) -match [regex]::Escape('TP_THEME=${THEME_LIDARR:-${THEME}}'))
                    Assert-Test 'own theme: THEME_LIDARR=hotpink in .env' ((Get-EnvText) -match '(?m)^THEME_LIDARR=hotpink$')
                    Assert-Test 'own theme: lidarr hotpink, radarr still dracula' ((Get-Row 'lidarr').Theme -eq 'hotpink  (own)' -and (Get-Row 'radarr').Theme -eq 'dracula')
                    Select-Row 'lidarr'
                    Invoke-Click $ui.BtnShared
                    $script:T.Step = 3
                }
                3 {
                    Assert-Test 'shared again: lidarr back on dracula' ((Get-Row 'lidarr').Theme -eq 'dracula' -and (Get-EnvText) -notmatch 'THEME_LIDARR') (Get-Row 'lidarr').Theme
                    Select-Theme 'catppuccin-mocha'
                    Invoke-Click $ui.BtnApply
                    $script:T.Step = 4
                }
                4 {
                    $c = Get-ComposeText
                    Assert-Test 'community: TP_COMMUNITY_THEME added' ([regex]::Matches($c, 'TP_COMMUNITY_THEME=').Count -eq 5) ([regex]::Matches($c, 'TP_COMMUNITY_THEME=').Count)
                    Assert-Test 'community: THEME_COMMUNITY=true' ((Get-EnvText) -match '(?m)^THEME_COMMUNITY=true$')
                    Assert-Test 'community: Jellyfin uses community-theme-options' ([IO.File]::ReadAllText((Join-Path $script:DataDir 'demo-jellyfin.css')) -match 'community-theme-options/catppuccin-mocha\.css')
                    Save-Shot $script:Window 'after-community'
                    Select-Row 'sonarr'
                    $boxes = @($ui.PanelAddons.Children)
                    Assert-Test 'add-ons listed for sonarr, 4k logo ticked' ($boxes.Count -ge 2 -and @($boxes | Where-Object { $_.IsChecked }).Count -eq 1) "$($boxes.Count)"
                    foreach ($b in $boxes) { $b.IsChecked = ($b.Tag -like '*darker*') }
                    Invoke-Click $ui.BtnAddons
                    $script:T.Step = 5
                }
                5 {
                    Assert-Test 'add-ons: sonarr now darker' ((Get-ComposeText) -match 'TP_ADDON=sonarr-darker\r?\n')
                    Assert-Test 'scripts: Update button counts 3' ($ui.TxtScriptsButton.Text -eq 'Update 3 scripts') $ui.TxtScriptsButton.Text
                    Invoke-Click $ui.BtnScripts
                    $script:T.Step = 6
                }
                6 {
                    $sp = Join-Path (Split-Path -Parent $script:Settings.ComposeFile) 'themes\hotio\98-themepark-radarr'
                    $txt = [IO.File]::ReadAllText($sp)
                    Assert-Test 'scripts: radarr script is theme.park''s newest (LF kept)' ($txt -match 'TP_HOTIO' -and $txt -notmatch "`r`n")
                    Assert-Test 'scripts: now up to date' ((Get-Row 'radarr').Script -eq 'Script up to date') (Get-Row 'radarr').Script
                    Invoke-Click $ui.BtnUndo
                    $script:T.Step = 7
                }
                7 {
                    Assert-Test 'undo: scripts back to the old ones' ((Get-Row 'radarr').Script -eq 'Script update available') (Get-Row 'radarr').Script
                    Invoke-Click $ui.BtnUndo
                    $script:T.Step = 8
                }
                8 {
                    Assert-Test 'undo: add-ons back' ((Get-ComposeText) -match 'TP_ADDON=sonarr-4k-logo')
                    Invoke-Click $ui.BtnUndo
                    $script:T.Step = 9
                }
                9 {
                    Assert-Test 'undo: community undone, dracula again' ((Get-EnvText) -match '(?m)^THEME=dracula$' -and (Get-ComposeText) -notmatch 'TP_COMMUNITY_THEME' -and [IO.File]::ReadAllText((Join-Path $script:DataDir 'demo-jellyfin.css')) -match 'theme-options/dracula\.css')
                    # A master folder: Env_* templates and no .env. The app must not write a .env there.
                    $m = Join-Path $script:DataDir 'master'
                    New-Item -ItemType Directory -Path $m -Force | Out-Null
                    [IO.File]::WriteAllText((Join-Path $m 'Env_Windows'), "HOTIO=./themes/hotio`nTHEME=nord`n")
                    [IO.File]::WriteAllText((Join-Path $m 'Env_Linux'), "HOTIO=./themes/hotio`nTHEME=nord`n")
                    $script:Settings.EnvFile = Join-Path $m '.env'
                    Save-AppSetting
                    Read-Stack
                    $script:T.Step = 10
                }
                10 {
                    Assert-Test 'master: list says master folder' ($ui.TxtStack.Text -match 'master folder') $ui.TxtStack.Text
                    Select-Theme 'aquamarine'
                    Invoke-Click $ui.BtnApply
                    $script:T.Step = 11
                }
                11 {
                    $m = Join-Path $script:DataDir 'master'
                    Assert-Test 'master: no .env written there' (-not (Test-Path -LiteralPath (Join-Path $m '.env')))
                    Assert-Test 'master: Env_* templates changed instead (asked first)' ([IO.File]::ReadAllText((Join-Path $m 'Env_Windows')) -match 'THEME=aquamarine' -and [IO.File]::ReadAllText((Join-Path $m 'Env_Linux')) -match 'THEME=aquamarine')
                    $script:Settings.EnvFile = ''
                    Save-AppSetting
                    Read-Stack
                    $script:T.Step = 12
                }
                12 {
                    Invoke-Click $ui.BtnSettings
                    Invoke-Click $ui.BtnHelp
                    Invoke-Click $ui.BtnAbout
                    Select-Theme 'nord'
                    Select-Row 'radarr'
                    Save-Shot $script:Window 'main-window-end'
                    $errs = @()
                    if (Test-Path -LiteralPath $script:LogPath) { $errs = @(Get-Content -LiteralPath $script:LogPath | Where-Object { $_ -match 'Error' }) }
                    Assert-Test 'no errors in the log' ($errs.Count -eq 0) ($errs -join ' | ')
                    $script:T.Step = 99
                }
                99 {
                    Write-TestLine 'DONE'
                    $script:TestTimer.Stop()
                    $script:Window.Close()
                }
            }
        } catch {
            Write-TestLine "FAIL  step $($script:T.Step) stopped: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
            $script:T.Step = 99
        } finally { $script:T.Busy = $false }
    })
$script:TestTimer.Start()
