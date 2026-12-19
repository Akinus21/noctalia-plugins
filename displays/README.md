# Displays

Full niri display control from inside Noctalia: every output option niri
controls, in a panel, with a bar widget for quick access. Each change is
applied live through niri IPC and persisted into the niri config, so it
survives a restart.

## Plugin

| Field | Value |
| --- | --- |
| ID | `akinus/displays` |
| Entries | Bar widget: `status`; panel: `control`; service: `engine` |
| Helper | `displays-helper` (Rust, source in `helper/`) |

## Requirements

- niri (developed against niri 26.04).
- `displays-helper` on `PATH` (or pointed to by the `helper_path`
  setting). Build it from `helper/` with `cargo build --release` and
  install the binary somewhere on `PATH`, e.g. `~/.local/bin`.

## Usage

Add the `akinus/displays:status` widget to the bar (Settings -> Bar).
It shows a monitor glyph and the number of enabled outputs; the tooltip
lists every output with its current mode. Clicking it opens the
control panel, which can also be toggled directly:

```sh
noctalia msg panel-toggle akinus/displays:control
```

The panel shows one output at a time (a tab per output), and each
output card splits its controls into Modes and Settings views.
Noctalia panels do not clip overflowing content, so the layout is
deliberately sized to always fit inside the panel frame. Between
the two views the card carries every control niri offers:

| Option | Live (niri IPC) | Persisted (config) |
| --- | --- | --- |
| Enable / disable (`on` / `off`) | yes | yes (`off` key) |
| Mode (every mode the output reports, plus Auto) | yes | yes (`mode`) |
| Custom mode | yes | yes (as a plain `mode` string) |
| Modeline | yes | **no — live only**, the config has no modeline key |
| Scale (presets, exact value, Auto) | yes | yes (`scale`) |
| Transform (all 8 rotations/flips) | yes | yes (`transform`) |
| Position (exact x/y, Auto, swap left/right with the neighbouring output) | yes | yes (`position`) |
| VRR: off / on / on-demand | yes | yes (`variable-refresh-rate`) |

On niri 26.04 the config surface and the IPC surface are the same
option set — there are no config-only output options — so everything
above is both live-appliable and persistable, with modeline the single
exception (it has no config key at all).

The swap buttons exchange the logical positions of two adjacent
outputs, which is the one-click fix for a reversed left/right pair.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `helper_path` | `string` | `""` | Path to the displays-helper binary. Empty: find it on `PATH` (Homebrew and `~/.local/bin` are probed too). |
| `show_label` (widget) | `bool` | `true` | Show the enabled-output count next to the bar widget icon. |

## How persistence works

`displays-helper apply` runs the live `niri msg output ...` command
first, then rewrites the output's block in the niri config:

- Blocks are matched by the output's `Make Model Serial` string, or by
  connector name (both are valid niri matchers; `surface-display.kdl`
  uses the connector name for the laptop panel). Files included from
  the main config are searched too; when several files hold a block
  for the output, the last one in include order is edited, mirroring
  niri's positional merging.
- An output with no block anywhere gets a new block, matched by
  make/model/serial, appended to the main `config.kdl`.
- The edited file is backed up first (`<file>.bak-<epoch>`), and the
  whole config is checked with `niri validate` after the write; on
  failure the backup is restored and the apply reports the error.
- Setting a value back to automatic (mode/scale/position Auto, VRR
  off, output on) removes the corresponding key from the block.

The panel never runs the helper itself: it issues requests through
shared plugin state and the `engine` service executes them one at a
time, re-reading the outputs after each apply so the panel always
shows niri's ground truth.

## Notes

- The outputs JSON niri reports carries `vrr_enabled` but not the
  on-demand sub-state, so after choosing On-demand the panel shows VRR
  as on; the choice itself is applied and persisted exactly.
- Disabling the last enabled output is possible from the panel, like
  from `niri msg` directly — the config change is still written, and
  the output can be re-enabled from a TTY with `niri msg output <name> on`.
- Helper test hooks: `DISPLAYS_NIRI_CONFIG` overrides the config path
  and `DISPLAYS_SKIP_LIVE=1` skips the live IPC call (persistence
  only). Both exist for testing against a copied config.
