# Autofill (AF) — a Noctalia launcher provider

One fuzzy search across **1Password**, **Linkding bookmarks**, and a
**local snippets vault**, behind the `/af` launcher prefix.

Open the launcher, type `/af`, then just keep typing: matches from
every enabled source merge into a single ranked list as you type.
Pick one and its value is copied to the clipboard, ready to paste
(Ctrl+V). There are no per-connector sub-prompts.

## Plugin

- Manifest id: `akinus/autofill`
- `af` — launcher provider entry (`launcher.luau`), bound to the `/af`
  prefix and deliberately kept out of the launcher's global search.
- `guard` — service entry (`service.luau`), the clipboard guard that
  performs the scheduled clipboard auto-clear the launcher entry
  cannot time itself.

## Usage

| Source | Search | Pick delivers | Notes |
| --- | --- | --- | --- |
| 1Password (`op:`) | `op item list` metadata only (title, username, URL), cached ≤ 5 min in memory | The item's password (or one-time code when it has no password) | The secret is fetched **only for the picked item, at pick time** — Iron's autofill rules. A locked vault fails closed with an unlock row. |
| Linkding (`ld:`) | Server-side search via the REST API | The bookmark's URL | Token read from a 0600 file at runtime, never from settings. |
| Snippets (`snip:`) | Local `snippets.toml` / `snippets.json` in the configured notebook folder | The snippet text | Non-secret items only (email, phone, boilerplate). Passwords never live here. |

Noctalia cannot type into other applications; the proven path (the
Bitwarden/rbw launcher plugin does the same) is **clipboard +
paste**:

1. Pick a result → value is copied → launcher closes → focus returns
   to your app → you press Ctrl+V.
2. The `guard` service **auto-clears the clipboard** after
   `clipboard_clear_seconds` (default 30) — but only if the
   clipboard still holds exactly the picked value; anything you
   copied since is left alone. Clipboard *history* managers may
   still retain the value; that is the same trade-off stock
   1Password makes.
3. Optional, off by default: `auto_paste` sends Ctrl+V via ydotool
   after a short delay. It is racy (focus must return first) and
   terminals want Ctrl+Shift+V, so it stays experimental.

Tip: bind a key to land directly in AF search, e.g. in Niri:
`noctalia msg panel-toggle launcher "/af"`.

## Setup

1. **1Password**: point `op_path` at your `op` executable (default:
   the `op-iron` distrobox wrapper). The vault must be unlocked for
   search to return items.
2. **Linkding**: create the token file with permissions 0600 —
   either `<plugin data dir>/linkding.token` or the path in
   `linkding_token_file` — containing only the API token.
3. **Snippets**: set `snippets_dir` to the snippets notebook folder
   in your notes repo clone, containing:
   - `snippets.toml` (canonical; parsed by the **af-helper** Rust
     companion — install it on PATH or set `helper_path`), or
   - `snippets.json` (same schema, no helper needed).
   Run `af-helper lint --file <notebook>/snippets.toml` to catch
   duplicate keys and secret-looking entries; passwords flagged by
   lint belong in 1Password instead.
4. Optionally copy `config.example.toml`'s values into your
   Noctalia config; every key also appears under
   Settings → Plugins → Autofill.

## Settings

Every setting lives under Settings → Plugins → Autofill (the same
keys are in `config.example.toml`):

- `enable_op`, `op_path` — 1Password source on/off, and the `op`
  executable to call.
- `enable_linkding`, `linkding_url`, `linkding_token_file` —
  Linkding source on/off, its base URL, and the 0600 token file.
- `enable_snippets`, `snippets_dir` — snippets vault on/off and the
  notebook folder that holds it.
- `helper_path` — optional explicit path to the af-helper companion
  (empty = find it on PATH).
- `clipboard_clear_seconds` — delay before the `guard` service
  auto-clears a picked value from the clipboard (0 disables).
- `auto_paste`, `auto_paste_delay_ms` — the experimental ydotool
  paste described under Usage.
- `max_results` — cap on the merged result list.

No secret is ever a setting; see the security rules below.

## Security rules (enforced by design)

- No secret is ever a plugin setting (settings files are plaintext).
- 1Password listing is metadata-only; one secret per pick, fetched
  fresh, dropped after the clipboard write; nothing secret is
  written to disk or logged by this plugin.
- The snippets vault holds non-secret text only — it syncs through
  a git repo, so treat everything in it as shareable-with-yourself.
- `/af` is deliberately **not** in the launcher's global search:
  credentials and personal snippets surface only behind the prefix.

## Layout

```
plugin.toml          manifest: settings + [[launcher_provider]] + [[service]]
launcher.luau        the /af provider: unified onQuery / onActivate
service.luau         clipboard guard (auto-clear timer)
common.luau          config, token file, clipboard insertion
core.luau            pure merge/rank + result-id routing (unit-tested)
connectors/op.luau        1Password via op (metadata cache, fetch-on-pick)
connectors/linkding.luau  Linkding REST (server-side search)
connectors/snippets.luau  snippets vault (af-helper TOML / native JSON)
translations/en.json setting labels
```
