# Spray Paint

Recolor the wallpaper and GTK icons to match the active Noctalia theme. Reads `~/.config/noctalia/colors.json`, extracts the palette with `matugen`, and applies an Oklch color transfer via the [`akspraypaint`](https://github.com/Akinus21/AKSprayPaint) CLI.

- **Wallpaper**: The recolored wallpaper is cached in `~/.cache/akspraypaint/` and reused on subsequent runs. Enable the wallpaper watch daemon for automatic recoloring on theme changes.
- **GTK Icons**: Recolored icons are written to `~/.local/share/icons/PurpleHaze/` and applied via `gsettings set org.gnome.desktop.interface icon-theme 'PurpleHaze'`. Enable the icon recoloring daemon for automatic updates on theme changes.

## Requirements

- [`akspraypaint`](https://github.com/Akinus21/AKSprayPaint) >= 0.0.78 (install via `brew install akinus/tap/akspraypaint`)
- `matugen` (for palette extraction; install separately if not bundled)
- A GTK icon theme installed at `/usr/share/icons/` (e.g. Adwaita or Papirus) — the recolored theme is derived from the currently active icon theme

## Usage

1. Install the plugin from the Noctalia plugin catalog.
2. Click **Recheck** to confirm `akspraypaint` is on PATH.
3. Pick a wallpaper and click **Set** for a one-shot recolor, or toggle **Enable wallpaper watch daemon** to keep it synced.
4. Pick a wallpaper and toggle **Enable icon recoloring daemon** to keep GTK icons synced with theme changes.
5. Use **Recolor icons now** for a one-shot icon recolor without the daemon.
6. Use **Clear wallpaper cache** or **Clear icons cache** to reset state.

## Architecture

- `watcher.luau` — background service: polls `~/.cache/akspraypaint/watch.pid`, writes `noctalia.state.daemon_running`
- `icons_watcher.luau` — background service: polls `~/.cache/akspraypaint/icons-watch.pid`, writes `noctalia.state.icons_watcher_running`
- `control.luau` — panel UI: install status, daemon toggles, wallpaper picker, recolor/clean buttons
- `status.luau` — bar widget: small daemon indicator, click opens the panel
- The `akspraypaint` CLI handles the actual recoloring work; this plugin is the orchestration layer
