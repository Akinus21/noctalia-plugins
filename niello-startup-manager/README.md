# Niello Startup Manager

Manage niri's `spawn-at-startup` entries from a Noctalia panel. Adds, edits,
deletes, and toggles startup programs without touching config files by hand.

## Plugin

| Field | Value |
| --- | --- |
| ID | `akinus/niello-startup-manager` |
| Entries | Bar widget: `status`; panel: `control` |

## Usage

Add the widget to your bar via Noctalia Settings → Widgets, or open the
control panel directly:

```
noctalia msg panel-toggle akinus/niello-startup-manager:control
```

Click the widget icon in the bar to open the panel.

### First run

On first open, the plugin:

1. Adds the spawn line to `~/.config/niri/config.kdl` (inside the `niri { }` block)
2. Creates `~/.config/niri/startup.sh` if it doesn't exist
3. Reloads the niri config automatically

After that, all changes are written directly to `startup.sh`.

## Startup entries

Each entry runs as your user when niri starts. Entries are written as
bash command lines to `startup.sh`, which is sourced by the spawn line
in `config.kdl`.

Use the panel to add, edit, delete, or disable entries. Changes take effect
immediately — niri is reloaded after every modification.

## Requirements

- niri (Noctalia's compositor — entries are niri-specific)
- Noctalia v5

## Notes

- `startup.sh` is created at `~/.config/niri/startup.sh`
- The spawn line is added inside the `niri { }` block in `config.kdl`
- Each entry runs as the logged-in user, not as root
- Disabling an entry comments it out in `startup.sh` rather than deleting it
