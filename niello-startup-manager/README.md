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

1. Creates `~/.config/niri/startup.kdl` if it doesn't exist
2. Adds `include "./startup.kdl"` to your `~/.config/niri/config.kdl`
3. Reloads the niri config automatically

After that, all changes are written directly to `startup.kdl`.

## Startup entries

Each entry runs as your user when niri starts.

- **Binary programs** use `spawn-at-startup "program" "arg1" "arg2"`
- **Shell commands** use `spawn-sh-at-startup "command --with args"` (pipes, variables, etc.)

Use the panel to add, edit, delete, or disable entries. Changes take effect
immediately — niri is reloaded after every modification.

## Requirements

- niri (Noctalia's compositor — entries are niri-specific)
- Noctalia v5

## Notes

- `startup.kdl` is created at `~/.config/niri/startup.kdl`
- The `include "./startup.kdl"` line is prepended to your `config.kdl`
- Each entry runs as the logged-in user, not as root
- Disabling an entry comments it out in `startup.kdl` rather than deleting it
