# Spray Paint

Recolor the current wallpaper to match the active Noctalia theme. The
plugin's watcher service reads Noctalia's palette (`~/.config/noctalia/colors.json`,
rendered by Noctalia's template engine), runs the `akspraypaint` CLI,
and **drops the recolored wallpaper into the folder the wallpaper panel
is using** (`noctalia.wallpaperDirectory()`), with that folder as the
CLI's working directory. The file lands as `<name>-spraypaint.<ext>`
next to the original.

**The plugin never applies the wallpaper.** Pick the dropped file from
the wallpaper panel yourself when you want it on screen. If you do apply
one of its outputs, the service remembers the original source and keeps
recoloring that — it never recolors a recolor.

## How it works

- `watcher` — a `[[service]]` entry that starts with the shell. It
  resolves the CLI, publishes status to shared plugin state, runs one
  recolor at startup (when automatic mode is on), and recolors again
  whenever the palette or the current wallpaper changes. It is the only
  entry that runs the CLI.
- `status` — bar widget: watcher status indicator, click opens the panel.
- `control` — panel UI: install status, automatic-mode toggle (runtime;
  the persistent default is the Settings page), one-shot source
  override, **Recolor now**, icon recolor, and cache management. The
  panel issues requests; the service executes them.

Open the control panel with: `noctalia msg panel-toggle akinus/spraypaint:control`

## Requirements

- `akspraypaint` >= 0.0.139 — install via `brew install akinus21/tap/akspraypaint`.
  The `--output-dir` / `--no-apply` flags the service drives were added
  in 0.0.139. The plugin resolves the binary via PATH, then
  `/home/linuxbrew/.linuxbrew/bin`, `~/.local/bin`, and `/usr/local/bin`,
  so it works even when the session PATH lacks the Homebrew prefix.
- `matugen` — bundled with the CLI release; used for palette extraction.
- The `akspraypaint` user template registered in Noctalia's config so
  `~/.config/noctalia/colors.json` is written on every theme change
  (see the CLI's README: "Setup").

## Settings

- **Enable automatic recoloring** — the watcher service drops a fresh
  recolor into the wallpaper folder on every theme change.
- **Fallback wallpaper** — recolor source used when the current
  wallpaper cannot be detected.
- **Show label** — show the watcher status label next to the bar widget icon.
