# Spray Paint

Recolor the wallpaper and GTK icons to match the active Noctalia theme. Reads `~/.config/noctalia/colors.json`, extracts the palette with `matugen`, and applies an Oklch color transfer via the `akspraypaint` CLI.

- **Wallpaper**: The recolored wallpaper is cached in `~/.cache/akspraypaint/` and reused on subsequent runs. Enable the daemon for automatic recoloring on theme changes.
- **GTK Icons**: Recolored icons are written to `~/.local/share/icons/PurpleHaze/` and applied via `gsettings set org.gnome.desktop.interface icon-theme 'PurpleHaze'`. The daemon keeps icons synced with theme changes automatically.

Open the control panel with: `noctalia msg panel-toggle akinus/spraypaint:control`

## Plugin

`akinus/spraypaint` provides:

- `status` — bar widget: daemon status indicator, click opens the panel
- `control` — panel UI: install status, unified daemon toggle, wallpaper picker, recolor/clean buttons

The panel IPC command is `noctalia msg panel-toggle akinus/spraypaint:control`.

## Usage

1. Install the plugin from the Noctalia plugin catalog.
2. Click **Recheck** to confirm `akspraypaint` is on PATH.
3. Pick a wallpaper and click **Set** for a one-shot recolor, or toggle **Enable AKSprayPaint daemon** to keep wallpaper and icons synced automatically.
4. Use **Recolor icons now** for a one-shot icon recolor without the daemon.
5. Use **Clear cache** or **Clear icons cache** to reset state.

## Requirements

- `akspraypaint` >= 0.0.78 — install via `brew install akinus/tap/akspraypaint`. The plugin resolves the binary via PATH, then `/home/linuxbrew/.linuxbrew/bin`, `~/.local/bin`, and `/usr/local/bin`, so it works even when the session PATH lacks the Homebrew prefix.
- `matugen` — for palette extraction; install separately if not bundled
- A GTK icon theme installed at `/usr/share/icons/` (e.g. Adwaita or Papirus) — the recolored theme is derived from the currently active icon theme

## Settings

- **Enable AKSprayPaint daemon** — run `akspraypaint gtkd` in the background so both the wallpaper and GTK icons auto-recolor on every theme change
- **Wallpaper** — the wallpaper file to keep in sync with theme changes (used by the daemon; the panel also accepts one-shot paths)
- **Show label** — show the daemon status label next to the bar widget icon
