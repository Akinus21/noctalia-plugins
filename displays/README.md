# Displays

Full niri display control from inside Noctalia: every output option niri
controls, in a panel, with a bar widget for quick access. Each change is
applied live through niri IPC and persisted into the niri config, so it
survives a restart.

## Plugin

| Field | Value |
| --- | --- |
| ID | `akinus/displays` |
| Entries | Bar widget: `status`; panel: `control`; service: `engine`; layer: `identify` |
| Helper | `displays-helper` (Rust, source in `helper/`) |

## Requirements

- Noctalia with plugin API 40 or newer (v5.4.0+): the identify
  overlay is a `[[layer]]` entry and the arranger uses
  `ui.pixelStream`.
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

Two whole-setup tools sit above the output tabs:

- **Identify** flashes a big number on every screen at once — one
  full-screen overlay instance per output, numbered in the same
  order as the panel tabs — so you can tell which physical monitor
  is which. Click anywhere (or wait about four seconds) to dismiss
  it.
- **Arrange** replaces the cards with a Windows-style canvas: one
  rectangle per enabled output, scaled to the real layout and
  labelled with its number, connector, and logical size. Drag a
  rectangle (edges snap to the other displays' edges) and release;
  dropping it onto another display swaps the two. The drop commits
  a whole layout, not one raw position: the row is compacted edge
  to edge (no gaps), the layout is normalised to the origin so no
  coordinate is ever negative, and the engine stages every moved
  output past the layout's right edge before placing it, so niri's
  overlap resolution never repositions a display on its own. Live
  via niri IPC and persisted to the config by serial, like every
  other apply.
  The canvas is a `ui.pixelStream` fed by a `displays-helper canvas`
  companion process, which renders the layout state the panel
  writes on every pointer move and exits on its own once the view
  has been closed for a few seconds.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `helper_path` | `string` | `""` | Path to the displays-helper binary. Empty: find it on `PATH` (Homebrew and `~/.local/bin` are probed too). |
| `show_label` (widget) | `bool` | `true` | Show the enabled-output count next to the bar widget icon. |

## How persistence works

Everything the plugin saves is keyed by the monitor's stable
identity — the `Make Model Serial` string from its EDID, which is
also how niri matches config blocks. Connector names (DP-5, DP-6,
...) are assigned by the kernel in probe order and change between
boots, so they are used only for live IPC and labels, never as
saved keys. Everywhere the plugin or helper takes an output, it
accepts either the identity or the current connector name and
resolves to both.

`displays-helper apply` runs the live `niri msg output ...` command
first, then rewrites the output's block in the niri config:

- Plugin-owned blocks live in `~/.config/niri/displays.kdl`, which
  the main `config.kdl` pulls in with
  `include optional=true "./displays.kdl"`. The main config on
  Niello systems is synced back to the stock template by
  `niello-init` at every login (and on a nightly timer), which used
  to delete the plugin's blocks outright — that, not connector-name
  drift, is what ate saved layouts. `displays.kdl` is not synced, so
  the blocks survive; only the one-line include is at risk.
- Blocks are matched by the output's `Make Model Serial` string, or
  by connector name (both are valid niri matchers;
  `surface-display.kdl` uses the connector name for the laptop
  panel). Files included from the main config are searched too; when
  several files hold a block for the output, the last one in include
  order is edited, mirroring niri's positional merging.
- An output with no block anywhere gets a new block, matched by
  make/model/serial, created in `displays.kdl`.
- Setting a position persists the position niri reports back after
  the live apply (niri can shift an output to resolve overlaps), not
  the requested one.
- Every edited file is backed up first (`<file>.bak-<epoch>`), and
  the whole config is checked with `niri validate` after the write;
  on failure the backups are restored and the apply reports the
  error.
- Setting a value back to automatic (mode/scale/position Auto, VRR
  off, output on) removes the corresponding key from the block.

`displays-helper ensure` is the housekeeping pass behind all this:
it creates `displays.kdl`, migrates any output blocks found in the
main config into it (blocks already in `displays.kdl` win), and
makes sure the include line is present. The `engine` service runs
it at startup, before every refresh, and once a minute, so a config
stomped by a `niello-init` sync heals itself within a minute.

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
- Helper test hooks: `DISPLAYS_NIRI_CONFIG` overrides the config
  path, `DISPLAYS_SKIP_LIVE=1` skips the live IPC call (persistence
  only), `DISPLAYS_OUTPUTS_JSON` feeds a canned `niri msg -j outputs`
  document, and `DISPLAYS_SKIP_VALIDATE=1` skips the `niri validate`
  pass. All exist for testing against a copied config.
