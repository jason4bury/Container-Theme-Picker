# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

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
