# To do

## Confirm on a real machine

- [ ] **Signed-in output**: `cf auth whoami` was only seen signed out; check which fields it adds when signed in, and that every action works against a real zone.
- [ ] **cf is a release candidate** (1.0.0-rc.7 when this was written). Recheck the commands with `--dry-run` when it reaches 1.0.

## Features

- [ ] **More than 50 zones**: page through `cf zones list` instead of reading the first page.
- [ ] **Purge by URL**: purge one URL or prefix, not only everything.
- [ ] **Edit DNS**: toggle the proxy on a record, and add or remove one.
- [ ] **Workers and Pages**: list scripts and projects, the latest deployment, and tail logs in a terminal.
- [ ] **Tunnels**: list `cloudflared` tunnels and their health.
- [ ] **Profiles**: switch the `cf` auth profile from the panel.
- [ ] **Analytics**: requests and cached share for the last day.
- [ ] **More languages**: only English and Portuguese ship; Omarchy runs in 50.

## Project

- [ ] **QML tests**: `tests/` covers `Model.js`, the translations and the manifest. Add offscreen tests for the panel and the keyboard handling.
- [ ] **Shared service**: with several monitors, each bar runs its own polling; share one.
