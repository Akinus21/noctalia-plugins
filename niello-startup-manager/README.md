# Niello Startup Manager

Manage niri's `spawn-at-startup` entries from a Noctalia panel. Adds, edits,
deletes, and toggles startup programs without touching config files by hand.

## Plugin

| Field | Value |
| --- | --- |
| ID | `akinus/niello-startup-manager` |
| Entries | Bar widget: `status`; service: `loader`; panel: `control` |

## Usage

Add the widget to your bar via Noctalia Settings → Widgets, or open the
control panel directly:

```
noctalia msg panel-toggle akinus/niello-startup-manager:control
```

Click the widget icon in the bar to open the panel.

### How startup works

A `loader` service entry runs when the shell starts — no panel visit
required. On every shell start it:

1. Loads the entries from `~/.config/niri/startup_entries.toml`
2. Regenerates `~/.config/niri/startup.sh` if it drifted from the entries
3. Guarantees the spawn line exists in `~/.config/niri/config.kdl`
   (appended at end of file, always at top level — a spawn line inside a
   block such as `input { }` makes the whole config invalid)
4. Publishes the enabled-entry count the bar widget displays

Execution is niri's job: at session start niri runs `startup.sh` via the
spawn line, so entries start with the session whether or not Noctalia —
let alone this panel — has been opened.

## Startup entries

Each entry runs as your user when niri starts. Entries are stored in
`startup_entries.toml` and written as bash command lines to `startup.sh`.

Use the panel to add, edit, delete, or disable entries. Changes are
saved immediately and niri's config is reloaded after every modification.

## Requirements

- niri (Noctalia's compositor — entries are niri-specific)
- Noctalia v5 (plugin_api 28)

## Notes

- `startup.sh` is created at `~/.config/niri/startup.sh`
- Each entry runs as the logged-in user, not as root
- Disabling an entry comments it out in `startup.sh` rather than deleting it
