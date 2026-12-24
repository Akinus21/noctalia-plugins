# Niello Handheld (Noctalia plugin)

Gamepad-first shell surfaces for Niello Handheld: a tile launcher,
quick settings, and a PIN unlock pad, all driven by the pad through
the Tongs daemon and themed entirely by Noctalia theme tokens.

## Plugin

Manifest id: `akinus/niello-handheld`

Entries:
- Widget `status`: bar widget showing the pad mode (SHELL or GAME),
  the active TDP profile and wattage, and battery in the tooltip.
- Panel `launcher`: gamepad-first tile launcher (Games / Apps /
  System sections plus a Running windows section).
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:launcher
- Panel `quick`: quick settings (TDP profile, refresh rate, Wi-Fi,
  on-screen keyboard, lock, input config reset, and the entry to
  the keybind surface).
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:quick
- Panel `pin`: gamepad PIN pad for session unlock.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:pin
- Panel `keybinds`: keybind settings for the InputPlumber shell
  profile. Every pad control with its current binding; bind by
  picking an action, or by pressing the physical control
  (press-to-capture, via Tongs). Bindings persist as a user
  InputPlumber profile shadowing the shipped one.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:keybinds
- Service `engine`: the only entry that runs the backend CLI
  (`tongs`); polls daemon state, builds the launcher tiles, keeps
  the running-window list, and executes panel requests serially.

All colours are Noctalia theme tokens; nothing is hardcoded, so
Purple Haze (and any future theme) applies unchanged.

## Usage

The plugin is enabled by default on Niello Handheld images. In
shell mode, Tongs maps the pad so D-pad and stick navigate the
panels and A activates: open the launcher from the bar widget or
with `noctalia msg panel-toggle akinus/niello-handheld:launcher`,
pick a tile to launch or focus it, and use the quick panel for TDP
and refresh changes. The keybind panel (from the quick panel's
Keybinds button) remaps any pad control: pick the control and an
action, or use Assign by press and press the physical control.
The PIN panel unlocks the session after the
Noctalia lock: enter the PIN with the pad and press Unlock;
verification, rate limiting and the 10-attempt latch live in
Tongs, and the PIN never substitutes for the account password
anywhere else.

## Requirements

Depends on the `tongs` daemon (manifest dependency `tongs`),
installed at /usr/bin/tongs by the Niello Handheld image, plus
InputPlumber and the hardware daemon Tongs drives. On a machine
without Tongs the panels open but show unknown state and every
action reports an error in the quick panel status line.

## Settings

- Show label (`show_label`): show mode and TDP as text next to the
  bar widget icon.

Known v1 limits (device iteration, M4): launcher tiles show
desktop-entry ids until the on-device pass adds Name and Icon
parsing; the OSD for TDP changes uses the quick panel status line
rather than a dedicated transient surface.
