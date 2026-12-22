# Niello Handheld (Noctalia plugin)

Gamepad-first shell surfaces for Niello Handheld, in the
akinus/niello-settings pattern: a Luau plugin whose engine service
is the only entry that runs the backend CLI (here, `tongs`).

Surfaces:
- status widget: pad mode (SHELL/GAME), TDP profile and watts,
  battery in the tooltip.
- launcher panel: tile grid in Games / Apps / System sections plus
  a Running section (open windows, doubles as the task switcher).
- quick panel: TDP profile, refresh rate, Wi-Fi, OSK, lock, input
  config reset.
- pin panel: gamepad PIN pad for session unlock. Verification,
  rate limiting and the 10-attempt latch live in Tongs
  (`tongs pin verify`); the PIN never substitutes for the account
  password anywhere else.

All colours are Noctalia theme tokens; nothing is hardcoded, so
Purple Haze (and any future theme) applies unchanged.

Known v1 limits (device iteration, M4): launcher tiles show
desktop-entry ids until the on-device pass adds Name/Icon parsing;
the OSD for volume/brightness/TDP uses the quick panel status line
rather than a dedicated transient surface.
