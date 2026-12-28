# Changelog

## 1.0.5

Marketplace review: Under Attack changes could overwrite a newer Cloudflare security level.

- Every Under Attack change, from the panel or the `attack` script command, now reads the zone's security level from Cloudflare first and plans from that, never from the level the panel last saw. A level set from the dashboard since then is no longer overwritten, and is the one saved to restore.
- Turning Under Attack on for a zone that already is changes nothing. Turning it off for a zone that is no longer Under Attack keeps the level it has now, says so, and forgets the saved level, which no longer applies. Off on a zone still Under Attack restores the saved level, or says it fell back to medium, and forgets the saved level only once Cloudflare accepted it.
- Development Mode works the same way: its current state is read first and it is changed only if it isn't already as asked.
- If that read fails or times out, nothing is changed and the status line says so.
- The `attack` and `devmode` script commands reply as soon as the read starts; the outcome shows on the status line.

## 1.0.4

Found by testing against a real Cloudflare account (12 zones; purge, Development Mode and Under Attack all confirmed live):

- Script commands that take a zone name (`purge`, `devmode`, `attack`, …) no longer pick the wrong zone when an account has two zones with the same name, such as one that was moved away and one that is active. They use the active one, and refuse a name that still matches more than one.

## 1.0.3

- Under Attack keeps the level to restore until an "off" actually succeeds. Before, a failed "off" (network error, rate limit, timeout) forgot it, so the retry fell back to medium.
- After every change, the zone's security level is read again, and a read that started before the change finished is thrown away and redone, so the panel never shows (or saves) the level from before the change.
- An Under Attack request that was waiting for the zone's level, and then found another change still running, now says so instead of being dropped quietly.

## 1.0.2

- Right-to-left languages (Arabic, Hebrew, Persian, Urdu): the zone rows, the labelled lines and the DNS records are laid out with anchors, so they mirror properly instead of overlapping.
- The status line keeps "status · plan" as one translatable string.
- The saved Under Attack levels (`levelsBefore`) are declared among the widget's defaults.

## 1.0.1

Security fixes from a review.

- Under Attack off acts only on a zone that is Under Attack, and on or off waits until the zone's level is known instead of guessing. The level a zone had before is saved in the widget's settings, so a shell restart doesn't lose it. When it isn't known, off says it fell back to medium.
- Development Mode and Under Attack ask for a second press, like purge. Zone keys act only once the cursor marks a zone, so typing into the panel can't change the first zone.
- Every `cf` run has a time limit, so a hung call can't freeze the widget; reads that find both readers busy wait in a queue.
- Control, bidi and zero-width characters are removed from record names and content, account and plan names; a copied record is one line.
- `cf` runs from your home folder, so a directory-bound auth profile can't be picked up by accident.
- Refreshing reads security levels again. CI actions are pinned to commits.

## 1.0.0

First release.

- Bar icon: the Cloudflare mark, dimmed while `cf` is logged out, and in the urgent color while a zone is in Development Mode or Under Attack. Left click opens the panel, right click opens the dashboard, middle click refreshes.
- Panel: your zones with status, plan and Development Mode time left, and DNS records folding out under each.
- Quick actions: purge everything (press twice), Development Mode, Under Attack, DNS records, copy, the dashboard, and details.
- Log in and out in a terminal through `cf`'s own browser flow.
- Search with more than eight zones; at most 40 drawn at once.
- Commands for scripts and key bindings, and a `demo` command for screenshots.
- English and Portuguese.
