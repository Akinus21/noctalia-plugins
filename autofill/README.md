# Autofill (AF) — a Noctalia launcher provider

One fuzzy search across **1Password**, **Linkding bookmarks**, and a
**local snippets vault**, behind the `/af` launcher prefix.

Open the launcher, type `/af`, then just keep typing: matches from
every enabled source merge into a single ranked list as you type.
Pick one and its value is copied to the clipboard, ready to paste
(Ctrl+V). There are no per-connector sub-prompts.

Status: **v0.1.0 scaffold** — see "What works / what is stubbed" in
the top-level README of this project. Not yet installed anywhere.

## Sources

| Source | Search | Pick delivers | Notes |
| --- | --- | --- | --- |
| 1Password (`op:`) | `op item list` metadata only (title, username, URL), cached ≤ 5 min (memory + a shared copy the guard service keeps warm) | The item's password (or one-time code when it has no password) | The secret is fetched **only for the picked item, at pick time** — Iron's autofill rules. A locked vault fails closed with an unlock row. The guard service refreshes the metadata cache before it expires (one list call per cache lifetime, long backoff while locked), so the first search of a session usually makes no `op` call of its own. |
| Linkding (`ld:`) | Server-side search via the REST API | The bookmark's URL | Token read from a 0600 file at runtime, never from settings. |
| Snippets (`snip:`) | Local `snippets.toml` / `snippets.json` in the configured notebook folder | The snippet text | Non-secret items only (email, phone, boilerplate). Passwords never live here. |

## Insertion

Noctalia cannot type into other applications; the proven path (the
Bitwarden/rbw launcher plugin does the same) is **clipboard +
paste**:

1. Pick a result → value is copied → launcher closes → focus returns
   to your app → you press Ctrl+V.
2. A guard service **auto-clears the clipboard** after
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

## Security rules (enforced by design)

- No secret is ever a plugin setting (settings files are plaintext).
- 1Password listing is metadata-only; one secret per pick, fetched
  fresh, dropped after the clipboard write; nothing secret is
  written to disk or logged by this plugin. The cross-entry cache
  the guard service keeps warm holds that same metadata (title,
  username, URL) as JSON in the shell's in-memory state channel —
  never on disk, and it can never contain a secret, because the
  list path never sees one.
- The snippets vault holds non-secret text only — it syncs through
  a git repo, so treat everything in it as shareable-with-yourself.
- `/af` is deliberately **not** in the launcher's global search:
  credentials and personal snippets surface only behind the prefix.

## Layout

```
plugin.toml          manifest: settings + [[launcher_provider]] + [[service]]
launcher.luau        the /af provider: unified onQuery / onActivate
service.luau         clipboard guard (auto-clear timer) + 1Password cache warmer
common.luau          config, token file, clipboard insertion
core.luau            pure merge/rank + result-id routing (unit-tested)
connectors/op.luau        1Password via op (metadata cache, fetch-on-pick)
connectors/linkding.luau  Linkding REST (server-side search)
connectors/snippets.luau  snippets vault (af-helper TOML / native JSON)
translations/en.json setting labels
```
