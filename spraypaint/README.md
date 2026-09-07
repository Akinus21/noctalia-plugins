# Spray Paint

Recolor the wallpaper and GTK icons to match the active Noctalia theme. Reads `~/.config/noctalia/colors.json`, extracts the palette with `matugen`, and applies an Oklch color transfer via the `akspraypaint` CLI.

- **Wallpaper**: The recolored wallpaper is cached in `~/.cache/akspraypaint/` and reused on subsequent runs. Enable the wallpaper watch daemon for automatic recoloring on theme changes.
- **GTK Icons**: Recolored icons are written to `~/.local/share/icons/PurpleHaze/` and applied via `gsettings set org.gnome.desktop.interface icon-theme 'PurpleHaze'`. Enable the icon recoloring daemon for automatic updates on theme changes.

Open the control panel with: `noctalia msg panel-toggle akinus/spraypaint:control`

## Plugin

`akinus/spraypaint` provides:

- `watcher` — background service: polls `~/.cache/akspraypaint/watch.pid`, writes `noctalia.state.daemon_running`
- `icons_watcher` — background service: polls `~/.cache/akspraypaint/icons-watch.pid`, writes `noctalia.state.icons_watcher_running`
- `status` — bar widget: small daemon indicator, click opens the panel
- `control` — panel UI: install status, daemon toggles, wallpaper picker, recolor/clean buttons

The panel IPC command is `noctalia msg panel-toggle akinus/spraypaint:control`.

## Usage

1. Install the plugin from the Noctalia plugin catalog.
2. Click **Recheck** to confirm `akspraypaint` is on PATH.
3. Pick a wallpaper and click **Set** for a one-shot recolor, or toggle **Enable wallpaper watch daemon** to keep it synced.
4. Toggle **Enable icon recoloring daemon** to keep GTK icons synced with theme changes.
5. Use **Recolor icons now** for a one-shot icon recolor without the daemon.
6. Use **Clear wallpaper cache** or **Clear icons cache** to reset state.

## Requirements

- `akspraypaint` >= 0.0.78 — install via `brew install akinus/tap/akspraypaint`
- `matugen` — for palette extraction; install separately if not bundled
- A GTK icon theme installed at `/usr/share/icons/` (e.g. Adwaita or Papirus) — the recolored theme is derived from the currently active icon theme

## Settings

- **Enable wallpaper watch daemon** — run `akspraypaint watch` in the background so the wallpaper auto-recolors on every theme change
- **Enable icon recoloring daemon** — run `akspraypaint icons watch` so GTK icons auto-recolor on every theme change
- **Wallpaper** — the wallpaper file to keep in sync with theme changes (used by the daemon; the panel also accepts one-shot paths)
- **Show label** — show the daemon status label next to the bar widget icon
