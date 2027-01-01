# Niello Handheld (Noctalia plugin)

Gamepad-first shell surfaces for Niello Handheld: quick settings,
a keybind settings surface, and a PIN unlock pad, all driven by
the pad through the Tongs daemon and themed entirely by Noctalia
theme tokens. (The launcher is Noctalia's stock launcher: Guide
opens it from Tongs, paired with the on-screen keyboard; the
plugin's own tile launcher was removed Dec 24, 2026.)

## Plugin

Manifest id: `akinus/niello-handheld`

Entries:
- Widget `status`: bar widget showing the pad mode (SHELL or GAME),
  the active TDP profile and wattage, and battery in the tooltip.
- Panel `quick`: quick settings (TDP profile, refresh rate, Wi-Fi,
  on-screen keyboard, lock, input config reset, and the entry to
  the keybind surface). Since 0.3.8 also: a display scale picker
  (1.25 / 1.5 / 1.75 via the niri output verb, read back from
  `niri msg outputs`; live-only — the image config pins 1.5 at
  boot) and a night-mode row driving Noctalia's native gamma
  engine (`nightlight.force` plus the night temperature, read
  back via `noctalia msg config-get nightlight`; no external
  colour-temperature tool is needed).
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:quick
- Panel `firstrun`: the first-run guide (Wi-Fi, Steam sign-in and
  library adoption, pad basics, done). Auto-opens once on a fresh
  install when the completion flag
  `~/.local/state/niello-handheld/firstrun-done` is absent;
  finishing or skipping writes the flag so it never auto-opens
  again. Re-open any time from the quick panel's "First-run guide"
  button.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:firstrun
- Panel `pin`: gamepad PIN pad for session unlock.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:pin
- Panel `keybinds`: keybind settings for the InputPlumber shell
  profile. Every pad control with its current binding; bind by
  picking an action, or by pressing the physical control
  (press-to-capture, via Tongs). Bindings persist as a user
  InputPlumber profile shadowing the shipped one.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:keybinds
- Panel `recents`: the library home for the 90% case ("resume
  the game I was playing"): running titles first, then
  installed Steam games and BoilR non-Steam shortcuts, most
  recently played first, as artwork tiles with playtime.
  Reached from the quick panel's Games button or by holding
  Guide (Tongs' tap/hold split); all parsing lives in Tongs
  (`tongs library list`), this panel only renders rows.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:recents
- Panel `network`: pad-navigable Wi-Fi and Bluetooth picker
  (list networks/devices, connect/disconnect, attempt
  pairing). Exists because Noctalia's control-centre network
  and Bluetooth pages can be opened by pad shortcut but
  their content never takes pad focus; all system work lives
  in the engine service.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:network
- Panel `pergame`: per-game performance page: TDP (profile
  or custom watts), launch preset, and the virtual gamepad
  target, for the focused app merged with every app that
  already has an override. Writes go through the engine
  service to the Tongs CLI's override table; this panel
  never edits tongs.toml itself.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:pergame
- Panel `profiles`: the per-app pad profile switcher
  (switch now for the focused app, associate a profile with
  an app, or create a new profile for an app as a copy of
  the one it is using). A switcher only — full profile
  editing lives in the Billet editor app.
  Toggle it with: noctalia msg panel-toggle akinus/niello-handheld:profiles
- Service `engine`: the only entry that runs the backend CLI
  (`tongs`); polls daemon state and executes panel requests
  serially.

All colours are Noctalia theme tokens; nothing is hardcoded, so
Purple Haze (and any future theme) applies unchanged.

## Usage

The plugin is enabled by default on Niello Handheld images. In
shell mode, Tongs maps the pad so D-pad and stick navigate the
panels and A activates: Guide opens Noctalia's stock launcher
(with the on-screen keyboard raised for search), and the quick
panel covers TDP and refresh changes. The keybind panel (from the quick panel's
Keybinds button) remaps any pad control: pick the control and an
action, or use Assign by press and press the physical control.
Since 0.3.0 the action picker is the full Tongs catalogue
(`tongs binds actions`): the shell's own actions, every niri
action, every Noctalia command, the full keyboard key list,
mouse targets, and a chord builder (toggle modifiers, pick any
key) — about 475 bindable targets in twenty categories,
presented as a category list with paged grids. Bindings to a
niri or Noctalia action ride the profile as InputPlumber DBus
events and the Tongs daemon executes them on the press.

Panel navigation: Noctalia gives panels Tab focus cycling only,
and in its own split-pane surfaces (Settings, Control Center)
Left/Right adjust the focused control instead of navigating, so
the quick and keybinds panels implement arrow navigation
themselves. Both declare `capture_keys` for the arrows and
Return and keep a grid cursor over their buttons: the stick or
arrow keys move the cursor in all four directions (the item
under it renders with the primary variant — the one fill
highlight in each panel; the keybind list's selected row and
the quick panel's current TDP are text markings, not fills)
and A/Return activates it, exactly like a click. Tab cycling
and pointer input are unchanged. The first Return after
opening a panel only arms the highlight, so a Tab-focused
Enter is never hijacked. Buttons that take an argument use a
closure `onClick`: Noctalia dispatches a string `onClick` by
global function name, so a spec like `"onPick:west"` silently
never fired from the pointer (fixed in 0.2.8; the quick
panel's TDP/refresh/Wi-Fi buttons and the PIN pad's digits
had the same defect).

Modifier actions in the keybind picker (Shift, Meta, Ctrl,
Alt) are labelled "(hold)": an InputPlumber keyboard target
follows the pad button's state, so the modifier applies only
while the button is held — it does not latch like the Steam
keyboard's shift.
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

OSD: volume and brightness pop Noctalia's own OSD via the niri
hardware-key binds. TDP, refresh-rate and Wi-Fi changes from
the quick panel pop the same centre-top OSD through the custom
kind (`noctalia msg osd-show`, gated by `[osd.kinds] custom` in
Niello's shipped Noctalia settings): the service shows the TDP
popup only after the follow-up `tongs state` poll reports the
requested profile, so it carries the wattage actually applied.
The quick panel status line remains as the persistent record.
