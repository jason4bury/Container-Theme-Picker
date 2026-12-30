<p align="center">
  <img src="assets/Container-Theme-Picker.png" alt="Container Theme Picker icon" width="128">
</p>

# Container Theme Picker

Pick one theme.park theme for all your Docker apps and Jellyfin, see it first, then apply it in one go.

![Version](https://img.shields.io/badge/version-v1.01-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Container-Theme-Picker)

## ✨ Features

Container Theme Picker is a PowerShell/WPF app for Windows. [theme.park](https://theme-park.dev) themes the web pages of apps such as Radarr, Sonarr, Lidarr, Prowlarr, SABnzbd and Tautulli. This tool reads your Docker Compose file and its `.env` file, shows which apps are themed and how, draws every theme in its own colours, and changes the theme for all of them (and Jellyfin) at once. Nothing changes until you click **Apply**, and every change can be undone.

- **Your apps**: every service that theme.park themes, whichever way it's done: linuxserver mods (`DOCKER_MODS=ghcr.io/themepark-dev/theme.park:<app>`, also inside a `|` list), hotio images (`TP_HOTIO=true` with the `98-themepark` script mounted) or `TP_THEME` alone. Each row shows the theme now, how it's themed, whether the container is running (from `docker ps`; "No container" when the app isn't set up) and, for hotio apps, whether the script is up to date. Jellyfin has its own row when you set it up.
- **Theme gallery**: a card for every theme.park theme, drawn from the theme's real colours, with search (and Clear) and **Show**: All, theme.park's own, Community themes, or New since the last check. Click a card to see a big made-up app page in that theme.
- **Always up to date**: theme.park adds and changes themes from time to time on its GitHub repo. Each start, and whenever you click **Check for new themes**, the tool fetches the current theme list and colours from [themepark-dev/theme.park](https://github.com/themepark-dev/theme.park) (falling back to theme-park.dev), keeps the last good copy for when you're offline, says when the themes were last checked, and marks new themes **New**. Each look-up gives up after 15 seconds.
- **Apply to every ticked app**: it changes `THEME=` in your `.env` (or the line in the compose file when the theme is written there), adds `TP_COMMUNITY_THEME=true` where a community theme needs it, shows you every change first, then asks before recreating the containers so they pick the theme up.
- **Own theme for one app**: gives an app its own variable (`TP_THEME=${THEME_SONARR:-${THEME}}` and `THEME_SONARR=` in the `.env`), after asking. **Back to the shared theme** puts it back on the shared one.
- **Add-ons**: tick theme.park add-ons for an app (such as a darker look or a 4K logo) and **Save add-ons** writes `TP_ADDON`.
- **Hotio scripts**: hotio apps run theme.park's `98-themepark` script from a folder you mount. The tool compares your copies with the newest ones on GitHub ("Script up to date" or "Script update available") and **Update scripts** backs yours up and downloads the newest, after asking.
- **Linuxserver mods**: these fetch the newest theme.park mod each time the container is made, so **Recreate to get the latest** recreates the ticked mod apps (after asking).
- **Jellyfin**: sets theme.park's CSS in Jellyfin's custom CSS (Dashboard > General > Branding) between two marker comments, and keeps any CSS of your own.
- **Master folders are safe**: if your compose file sits in a folder of `Env_*` templates with no `.env` (a master copy you copy from), it never writes a `.env` there. It offers to change the theme in the `Env_*` templates instead, after asking.
- **Undo last change**: every file it changes (and Jellyfin's old CSS) is backed up first, so **Undo last change** puts it all back.
- **Recreate with a log**: recreating runs `docker compose -p <project> -f <file> up -d --no-deps --force-recreate <apps>` for just the apps that changed, with Docker's output in the log box.
- **Stacks on a NAS**: **Docker on** in Settings points every docker command (Running, Detect, Recreate) at another machine, such as a Synology over SSH (`ssh://user@nas:port`) or a docker context. The list is read through your mapped drive, and Recreate runs `docker compose` on the NAS itself over SSH, with the NAS's own paths. Apps with no container there are left out.
- **Safe recreating**: it refuses to recreate when the chosen Docker doesn't run those apps in your project (that would make new copies instead of changing yours), or when Docker on is this PC but the compose file uses NAS-only folders such as `/volume1/...`.
- **NAS paths**: say where a NAS folder is on this PC (`/volume1/homes/me = J:\`) and the hotio scripts on the NAS are checked and updated through that drive. Detect fills it in for you.
- **Duplicate lines**: an app with the same environment line twice (two `DOCKER_MODS` lines, say) is flagged, because Docker uses only the last one.
- **Light, dark or the same as Windows**, slim scroll bars, Help (F1) and About. It remembers the window's size and place.

## 🖼️ Screenshots

![Your apps, the gallery and the preview](docs/screenshots/main-window.png)

![The same, dark](docs/screenshots/main-window-dark.png)

![A community theme applied, dark](docs/screenshots/community-theme-dark.png)

![Settings](docs/screenshots/settings.png)

*The screenshots are of the demo: a made-up stack, a pretend Docker and a pretend Jellyfin.*

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- The `docker` command with `docker compose` on this PC (Docker Desktop, or just the Docker CLI) to see which containers are running and to recreate them. For a stack on a NAS, Docker on the NAS reachable over SSH with a key (Help > More says how to set it up on a Synology). Without Docker the tool can still read and change your files; you recreate the containers yourself.
- Optional: a Jellyfin server and an API key (Dashboard > API Keys).

## 📦 Installation

1. Download `Container-Theme-Picker-v1.01.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Container Theme Picker.cmd** in the unzipped folder. It makes a **Container Theme Picker** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Container Theme Picker.cmd**.

**Just looking:** start it with `-Demo` (`powershell -ExecutionPolicy Bypass -File src\Container-Theme-Picker.ps1 -Demo`) to try it on a made-up stack with a pretend Docker and a pretend Jellyfin. Nothing real is touched.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Container Theme Picker v<version>\`, zips that folder as `..\Builds\Container-Theme-Picker-v<version>.zip` for the GitHub release, refreshes `..\Builds\Container Theme Picker.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1` draws the icon. `tools\Test-Engine.ps1` tests reading and changing compose and `.env` files, Undo, the theme colours and Jellyfin's CSS on made-up files in `%TEMP%` (`-Online` also checks theme.park's GitHub). `tools\Test-Docker.ps1` makes a throwaway compose project (`ctp-test-<number>`) with two tiny containers and a Jellyfin on 127.0.0.1, applies, recreates and undoes, then takes it all down again. `tools\Test-Start.ps1` is the start test on the demo, in light and dark. None of them is part of the release; in test mode the tool only writes inside `%TEMP%`, only recreates `ctp-test` projects and only talks to a Jellyfin on 127.0.0.1.

## 🚀 Usage

1. Start Container Theme Picker (the shortcut, the Start menu, or **Container Theme Picker.cmd**).
2. Click **Settings**. Pick your compose file (and the `.env` file if it isn't beside it), click **Detect** for the project name, and, if you like, fill in Jellyfin's address and API key and click **Test**. Click **Save**.
3. **Your apps** lists every themed app. Untick any you want to leave alone.
4. Click a theme in the gallery to see it in the preview, then click **Apply <theme> to N apps**. Check the list of changes and say yes.
5. When it asks, let it recreate the containers (or do it yourself later), then reload the apps' pages.
6. Changed your mind? Click **Undo last change**.

## ⚙️ Configuration

**Settings** has the compose file, the `.env` file (blank means the one beside the compose file) and the project name (each with Clear; **Browse...** and **Detect**, which asks `docker compose ls`), **Docker on** (blank for this PC, `ssh://user@nas:port` for a NAS, or a docker context's name; **Test** only reads) and **NAS paths** (such as `/volume1/homes/me = J:\`), Jellyfin's address and API key (each with Clear, and **Test**, which only reads), and the look (Light, Dark or the same as Windows). Settings stays open after Save.

It starts blank: no compose file until you pick one.

**Where settings live:** your settings are in `%APPDATA%\Container Theme Picker\settings.json` (the Jellyfin API key in it is encrypted for your Windows account). The backups that Undo uses are in `%APPDATA%\Container Theme Picker\history\`, one folder per change, the last good copy of the theme list and colours is in `cache\`, and the log is `Container Theme Picker.log` beside them. They stay on your PC and are never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch them.

**What it sends:** it reads theme lists, CSS and hotio scripts from theme.park's GitHub repo and theme-park.dev, talks to the Jellyfin you set up, and runs `docker` on this PC (which, with Docker on set, talks to that machine over SSH). Nothing else.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

The themes are theme.park's ([theme-park.dev](https://theme-park.dev), MIT licence). Docker, Jellyfin and the apps named here are their owners'; this tool is not made by or connected with any of them.

Created by Jason Rhodes, built with Claude (Anthropic).
