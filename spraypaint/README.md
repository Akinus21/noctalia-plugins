# Spray Paint

Recolor the wallpaper to match the active Noctalia theme. Reads `~/.config/noctalia/colors.json`, extracts the palette with `matugen`, and applies an Oklch color transfer via the [`akspraypaint`](https://github.com/Akinus21/akspraypaint) CLI. The recolored wallpaper is cached and reused on subsequent runs.

When the watch daemon is on, the wallpaper auto-recolors on every theme change. Without the daemon, click **Set** in the control panel for a one-shot recolor.

This is a v5-native re-implementation of [`akspraypaint-provider`](https://github.com/Akinus21/noctalia-plugins/tree/main/akspraypaint-provider). The old v4 plugin used Quickshell QML and the `Quickshell.Io` `Process` type; v5 plugins are trusted unsandboxed Luau and use `noctalia.runAsync` / `noctalia.runStream` instead.

## Plugin

| Field | Value |
| --- | --- |
| ID | `akinus/spraypaint` |
| Entries | Bar widget: `status`; panel: `control`; service: `watcher` |
| Panel command | `noctalia msg panel-toggle akinus/spraypaint:control` |

## Requirements

- `akspraypaint` CLI on `PATH`. Install via Homebrew: `brew install akspraypaint`
- `matugen` for theme color extraction. Pulled in as a Homebrew dependency by the `akspraypaint` formula; not strictly required if you point the plugin at a pre-extracted colors.json.
- A Linux desktop compositor that ships one of `swww`, `hyprpaper`, `swaybg`, or `feh` (auto-detected by `akspraypaint`).

## Usage

Add the bar widget, open the panel, and pick a wallpaper:

1. **Settings → Plugins → Spray Paint**, or click the bar widget.
2. The first card shows whether `akspraypaint` is on `PATH`. Click **Recheck** if you just installed it.
3. Pick a wallpaper in the **Wallpaper** field and click **Set** for a one-shot recolor.
4. Flip **Enable watch daemon** to keep the wallpaper in sync with theme changes.

The bar widget shows `running` / `stopped` (or just an icon, if you turn off the label). Clicking it opens the control panel.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `enable_daemon` | `bool` | `false` | Run `akspraypaint watch` in the background. Toggling off stops the daemon via its PID file. |
| `last_wallpaper` | `file` | `""` | Source image. The watch daemon and one-shot recolor use this. |
| `cache_dir` | `folder` | `~/.cache/akspraypaint` | Where recolored wallpapers and the daemon PID file live. **Clear cache** clears it. |
| `show_label` | `bool` | `true` | Show `running` / `stopped` next to the bar widget glyph. |

`enable_daemon`, `last_wallpaper`, and `cache_dir` are shared across every entry. `show_label` is per-widget-instance.

## IPC

Open the control panel:

```sh
noctalia msg panel-toggle akinus/spraypaint:control
```

Stop the watch daemon explicitly:

```sh
noctalia msg plugin akinus/spraypaint:watcher all stop
```

(Treat the `stop` message as advisory: `onExit` is the source of truth for cleanup.)

## Notes

- **Filesystem writes** are limited to the akspraypaint cache directory (`~/.cache/akspraypaint`) and the `last_wallpaper` setting. The plugin does not write to the wallpaper source itself — the actual recolor is done by the `akspraypaint` binary, which produces a new file alongside the source.
- **No network calls.** Both `akspraypaint` and `matugen` are local.
- **Process model:** the daemon (`akspraypaint watch`) is started detached via `noctalia.runAsync`. The plugin tracks its state by polling the PID file (`<cache_dir>/watch.pid`) every 5 seconds, so an external kill of the daemon is reflected in the bar widget within one poll.
- **Daemon cleanup:** `onExit` (`reason` in `disable | uninstall | shutdown`) sends the daemon `SIGTERM` and removes its PID file. The plugin does **not** cover `SIGKILL` or process crashes — if you kill the daemon by hand, the bar widget will catch up within 5 seconds.
- **Wallpaper setter detection** (`swww` / `hyprpaper` / `swaybg` / `feh`) is done inside the `akspraypaint` binary; the plugin does not care which one is in use.
- **matugen** is technically optional — `akspraypaint` reads `~/.config/noctalia/colors.json` directly. The plugin declares it as a dependency because the v1 of `akspraypaint` shells out to `matugen` to *write* that file when the theme changes; if you manage `colors.json` by other means, `matugen` is not needed.
