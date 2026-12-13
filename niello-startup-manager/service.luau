--!nonstrict
-- Niello Startup Manager: loader service.
--
-- Runs at shell start — no panel needs to be opened. It loads the
-- startup entries, keeps startup.sh in sync with startup_entries.toml,
-- guarantees the niri spawn-at-startup line exists at top level in
-- config.kdl, and publishes the enabled-entry count for the bar widget.
--
-- Execution of the entries themselves is niri's job: niri runs
-- startup.sh via that spawn line when the session starts. This service
-- makes sure the wiring is always in place and the entries are loaded
-- before anyone opens the panel.

local common = require("./common.luau")

local entries, added = common.initialize()

noctalia.log(
  "niello-startup-manager: loaded "
    .. #entries
    .. " startup entries at shell start"
    .. (added and "; added the missing spawn-at-startup line to config.kdl" or "")
)
