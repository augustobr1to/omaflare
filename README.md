# Omaflare

[![CI](https://github.com/augustobr1to/omaflare/actions/workflows/ci.yml/badge.svg)](https://github.com/augustobr1to/omaflare/actions/workflows/ci.yml)

Cloudflare in the [Omarchy](https://omarchy.org) bar, through the Cloudflare CLI (`cf`).

<img src="preview.png" alt="The Omaflare panel: three zones, one in Development Mode and Under Attack, with quick actions on each" width="420">

The picture uses the built-in demo data, not a real account.

- **Bar icon**: the Cloudflare mark, dimmed while `cf` isn't logged in, and in the urgent color while a zone is left in Development Mode or Under Attack. Left click opens the panel, right click opens the dashboard, middle click refreshes.
- **Header**: how many zones and which `cf` auth profile, and three buttons: the dashboard, refresh, and log in or out (in a terminal, with `cf auth login` / `cf auth logout`).
- **Zones**: one block each, with its status and plan, how long Development Mode has left, and the security level once it's been read. Pending, moved and paused zones say so.
- **Quick actions** on each zone: **purge everything**, **Development Mode** on or off, **Under Attack** on or off (each asks for a second press; off restores the level the zone had before, or `medium` if that isn't known), **DNS records**, **copy** (name, zone ID, account ID or name servers), the zone in the **dashboard**, and **details** (account, name servers, security level).
- **DNS records**: fold out under a zone, with type, name, content and whether each is proxied. A click copies a record's content. The first 100 are shown.
- **Search**: with more than eight zones, a search field filters by name, account, plan or status. At most 40 zones are drawn at once, out of the first 50.

## Keyboard

| Key | Action |
| --- | --- |
| `j` / `k`, arrows | move; the zone keys below act only once the cursor marks a zone |
| `Enter`, `d` | show or hide the selected zone's DNS records |
| `x` | purge everything cached for the zone (press twice within four seconds) |
| `m` | Development Mode on or off (press twice) |
| `u` | Under Attack on or off (press twice) |
| `o` | open the zone in the dashboard |
| `c` | open the copy chooser, then a digit or Enter picks what to copy |
| `i` | show or hide details |
| `r` | refresh |
| `/` | search zones |
| `Esc` | close |

## Install

```bash
omarchy plugin add https://github.com/augustobr1to/omaflare --enable
omarchy bar put augustobr1to.omaflare --section right
```

Requires the Cloudflare CLI, `cf` (for example `yay -S cloudflare-cli`), logged in once with `cf auth login`, or let the panel do it. Copying needs `wl-copy`. Omaflare uses whichever auth profile `cf` picks by default; set `CLOUDFLARE_API_TOKEN` in your session to use a token instead.

## Remove

```bash
omarchy plugin remove augustobr1to.omaflare
```

This removes the widget only; `cf` and its login stay as they are.

## Settings

| Setting | Default | What it does |
| --- | --- | --- |
| `label` | `Off` | Optional text beside the bar icon: `Profile` (the `cf` auth profile) or `Title` (Omaflare). |
| `refreshIntervalMin` | `10` | How often `cf auth whoami` runs while the panel is closed. |

When you turn Under Attack on, the zone's previous security level is saved in the widget's own `levelsBefore` entry in `shell.json`, so turning it off after a shell restart still puts that level back. Nothing else is written.

While the panel is closed, only `cf auth whoami` runs. Zones are read from the Cloudflare API when the panel opens and every minute while it stays open; DNS records and security levels only when you open them.

## Commands

For scripts and Hyprland key bindings, through `omarchy-shell augustobr1to.omaflare <command>`:

| Command | What it does |
| --- | --- |
| `toggle`, `open`, `close` | show or hide the panel |
| `status` | print whether `cf` is signed in, and as which profile |
| `zones` | print the zone names (once the panel has loaded them) |
| `refresh` | read everything now |
| `login`, `logout` | log in or out in a terminal |
| `purge <zone>` | purge everything cached for a zone, by name |
| `devmode <zone> <on\|off>` | Development Mode on or off |
| `attack <zone> <on\|off>` | Under Attack on or off. `off` acts only on a zone that is Under Attack. Prints `ok`, `restored to medium`, `reading level first` (it goes ahead once the level is read), `already on`, `not on` or `busy` |
| `dns <zone>`, `details <zone>` | show or hide a zone's records or details |
| `dashboard [zone]` | open the dashboard, or a zone in it |
| `copy <zone> <name\|zoneId\|accountId\|nameServers>` | copy something about a zone |
| `search <text>` | filter the zone list |
| `demo <connected\|attack\|signedout\|large>` | show invented zones instead of yours; `demo ""` goes back |

A key binding that purges a site you deploy often, in `~/.config/hypr/bindings.lua` (pick a key that's free on your setup; `omarchy menu keybindings --print` lists the ones in use):

```lua
o.bind("SUPER + ALT + P", "Purge example.com", "omarchy-shell augustobr1to.omaflare purge example.com")
```

What's planned is in [TODO.md](TODO.md), and what changed is in [CHANGELOG.md](CHANGELOG.md).

## Safety

- Every command runs as an argv list, never through a shell. A zone ID reaches `cf` only if it is 32 hex characters; request bodies are fixed text chosen from known values, never built from API output.
- Purging, Development Mode and Under Attack ask for a second press, and the keys act only on the zone the cursor visibly marks. The commands for scripts don't ask, since a script asking is the confirmation.
- Under Attack never acts on a guess: while a zone's level is unknown it is read first, and `off` leaves a zone that isn't Under Attack alone.
- Every `cf` run has a time limit (30 seconds, 60 for changes) and runs from your home folder, so a hung call can't freeze the widget and a directory-bound `cf` profile can't be picked up by accident.
- Logging in and out happen in a terminal you can see, through `cf`'s own browser flow. Omaflare never reads or stores a token.
- Everything the API returns is bounded, checked, and shown as plain text: zone names must be DNS names, IDs must be hex, statuses and record types must be known values, and lists are capped. Control characters and invisible bidi or zero-width marks are removed from names and record content, so a copied record is always one visible line.

`tests/` covers this, including markup-shaped names and option-shaped IDs. The commands were checked against `cf … --dry-run`.

## Develop

```bash
node --test tests/*.test.js
omarchy plugin validate .
omarchy agent look plugin . --set demoState=connected   # or attack, signedout, large
```

To run your changes, push them and run `omarchy plugin update augustobr1to.omaflare`.

## License

MIT. Omaflare is not affiliated with Cloudflare, Inc. or with Omarchy. Cloudflare is a trademark of Cloudflare, Inc.
