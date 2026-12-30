# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.01] - 2026-12-30
Stacks that run on a NAS.

### Added
- Settings > Docker on: blank for this PC, `ssh://user@host:port` for a NAS (such as a Synology over SSH), or a docker context's name. Every docker command (Running, Detect, Recreate) uses it. **Test** asks that Docker for its version and the project it runs from your compose file.
- Settings > NAS paths (such as `/volume1/homes/me = J:\`): hotio scripts on the NAS are checked and updated through your mapped drive. Detect fills it in when Docker is on a NAS.
- Detect finds the project on a NAS by the compose file's name (also when Synology lists the file twice, as /var/services/homes/... and /volume1/homes/...).
- With Docker on the NAS over SSH, Recreate runs `docker compose` on the NAS itself (`ssh ... docker compose -f /volume1/.../docker-compose.yml ...`), using NAS paths: compose reads `env_file` and other files with the NAS's own paths, which don't exist on this PC.
- Recreate leaves out apps that Docker has no container for (recreating would start them) and says so.
- A warning in How (and the status line) when an app has the same environment line twice, such as two `DOCKER_MODS` lines: Docker uses only the last one.
- Help > More: setting up SSH and Docker on a Synology, step by step.

### Changed
- Clearer words in the list, each with a tooltip: Running says Running, Exited, No container (was "not made"), Unknown (was "?"), and Reachable / Not reachable for Jellyfin; Script says Script up to date, Script update available (was "Newer version"), Script file missing, Script folder unknown (was "Not on this PC"), Couldn't check script and No script mounted; How says Theme setting only (was "TP_THEME only"); "..." is now Checking....

### Fixed
- Recreate could make new copies of a NAS stack on this PC's Docker Desktop. It now refuses when the chosen Docker doesn't run those apps in the project, and when Docker on is this PC but the compose file uses NAS-only folders (`/volume1/...`, `/share/...`, `/mnt/user/...`). It checks again just before running.
- With a key written twice, the last one now counts (as in docker compose), so a theme.park mod on the second `DOCKER_MODS` line is found.
## [1.00] - 2026-12-27
First release.

### Added
- Your apps: reads a Docker Compose file and its `.env`, and lists every service theme.park themes (linuxserver mods, also in a `|` list; hotio images with the `98-themepark` script; `TP_THEME` alone) with its theme now, how it's themed and whether it's running, plus a Jellyfin row.
- Theme gallery: a card for every theme.park theme drawn from its real CSS colours, search with Clear, Show (all, theme.park's own, community, new), and a big made-up app page as the preview.
- Always up to date: the theme list and colours come from theme.park's GitHub repo at each start and on Check for new themes (15-second limit, theme-park.dev as the fallback), the last good copy is kept for offline use, the date of the last check is shown and new themes are marked New.
- Apply: changes `THEME` in the `.env` (or the compose line), adds or clears `TP_COMMUNITY_THEME` for community themes, shows every change first and asks before recreating the changed containers.
- Own theme for this app (`THEME_<APP>` in the `.env`, after asking) and Back to the shared theme.
- Add-ons: tick theme.park add-ons for an app and save them to `TP_ADDON`.
- Hotio scripts: compares your `98-themepark` scripts with the newest on GitHub; Update scripts backs them up and downloads the newest (asks first).
- Recreate to get the latest: recreates linuxserver mod apps so they fetch the newest theme.park mod (asks first).
- Jellyfin: sets theme.park's CSS in the Branding custom CSS between marker comments, keeping your own CSS.
- Master folders (`Env_*` templates and no `.env`) never get a `.env`; the tool offers to change the `Env_*` templates instead.
- Undo last change: every changed file and Jellyfin's old CSS are backed up first.
- Recreating with `docker compose up -d --no-deps --force-recreate` for just the changed apps, with Docker's output in a log box.
- Settings (compose file, `.env`, project with Detect, Jellyfin address and encrypted API key with Test), Light/Dark/same as Windows, Help (F1), About, and a `-Demo` mode with a made-up stack.
