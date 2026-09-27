--!nonstrict
-- Niello Startup Manager: control panel.
--
-- Manages niri spawn-at-startup entries via a startup.sh bash script.
-- onOpen adds the spawn line to config.kdl if missing.
-- Each entry runs as the logged-in user when niri starts.

local ENTRY_COUNT_KEY = "entry_count"

-- Paths
local SHELL_SCRIPT
local STARTUP_TOML
local CONFIG_KDL
local SPAWN_LINE = 'spawn-at-startup "bash" "-c" "source /etc/profile && bash ~/.config/niri/startup.sh"'

-- State
local entries = {}
local niri_configured = false
local show_add_form = false
local new_cmd = ""
local new_args = ""
local edit_index = nil
local edit_cmd = ""
local edit_args = ""
local status_msg = ""
local status_ok = true

-- ----------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------

local function set_status(ok, msg)
	status_ok = ok
	status_msg = msg
end

local function read_file(path)
	return noctalia.readFile(path) or ""
end

local function write_file(path, content)
	if content == "" or content == nil then
		noctalia.removeFile(path)
	else
		noctalia.writeFile(path, content)
		-- Verify write succeeded by reading back
		local verify = noctalia.readFile(path)
		if verify == nil then
			noctalia.log("NielloStartupManager: write_file failed for " .. path)
		end
	end
end

-- ----------------------------------------------------------------
-- config.kdl management
-- ----------------------------------------------------------------

-- Returns true if config.kdl already contains the SPAWN_LINE.
local function has_spawn_line()
	return read_file(CONFIG_KDL):find(SPAWN_LINE, 1, true) ~= nil
end

-- Inserts SPAWN_LINE inside the niri { } block in config.kdl.
local function add_spawn_line()
	local content = read_file(CONFIG_KDL)
	if content == "" then return end

	-- Find the niri { block's closing brace by tracking {} depth
	-- while ignoring content inside quoted strings.
	local in_string = false
	local depth = 0
	local insert_pos = nil
	local i = 1

	while i <= #content do
		local c = content:sub(i, i)
		if c == '"' and (i == 1 or content:sub(i - 1, i - 1) ~= "\\") then
			in_string = not in_string
		end
		if not in_string then
			if c == "{" then
				depth = depth + 1
			elseif c == "}" then
				if depth == 1 then
					insert_pos = i - 1
					break
				end
				depth = depth - 1
			end
		end
		i = i + 1
	end

	if insert_pos then
		local before = content:sub(1, insert_pos)
		local after = content:sub(insert_pos + 1)
		write_file(CONFIG_KDL, before .. "\n" .. SPAWN_LINE .. "\n" .. after)
	else
		write_file(CONFIG_KDL, content .. "\n" .. SPAWN_LINE .. "\n")
	end
end

-- ----------------------------------------------------------------
-- startup_entries.toml persistence
-- ----------------------------------------------------------------

local function save_entries_toml(list)
	local lines = { "# startup_entries.toml — managed by Niello Startup Manager", "" }
	for _, e in ipairs(list) do
		local cmd_str = table.concat(e.cmd, " "):gsub('"', '\\"')
		table.insert(lines, "[[entry]]")
		table.insert(lines, '  cmd = "' .. cmd_str .. '"')
		table.insert(lines, "  shell = " .. (e.shell and "true" or "false"))
		table.insert(lines, "  enabled = " .. (e.enabled and "true" or "false"))
		table.insert(lines, "")
	end
	write_file(STARTUP_TOML, table.concat(lines, "\n"))
end

local function load_entries_toml()
	local content = read_file(STARTUP_TOML)
	noctalia.log("NielloStartupManager: TOML read, length=" .. #content .. ", path=" .. tostring(STARTUP_TOML))
	if content == nil or content == "" then
		-- Fallback: try startup.sh if it has entries (legacy format)
		local sh_content = read_file(SHELL_SCRIPT)
		if sh_content and sh_content ~= "" then
			local result = {}
			for _, line in ipairs(sh_content:split("\n")) do
				local trimmed = line:match("^%s*(.*)$")
				if trimmed and trimmed ~= "" and not trimmed:find("^#") and not trimmed:find("^!") then
					local tokens = {}
					for token in trimmed:gmatch("%S+") do table.insert(tokens, token) end
					if #tokens > 0 then
						table.insert(result, { cmd = tokens, shell = false, enabled = true })
					end
				end
			end
			if #result > 0 then
				save_entries_toml(result)
				return result
			end
		end
		return {}
	end

	local result = {}
	local current = nil
	local in_entry = false
	for _, raw_line in ipairs(content:split("\n")) do
		local trimmed = raw_line:match("^%s*(.*)$")
		local is_blank = (trimmed == "" or trimmed:find("^#"))
		if is_blank then
			if current and #current.cmd > 0 then
				table.insert(result, current)
				current = nil
			end
			in_entry = false
		elseif trimmed:find("^[[entry]]") then
			current = { cmd = {}, shell = false, enabled = true }
			in_entry = true
		elseif in_entry and current and trimmed:find("^cmd%s*=") then
			local v = trimmed:gsub("^cmd%s*=%s*\"", ""):gsub("\"%s*$", ""):gsub('\\"', '"')
			for w in v:gmatch("%S+") do table.insert(current.cmd, w) end
		elseif in_entry and current and trimmed:find("^shell%s*=") then
			current.shell = trimmed:match("true") ~= nil
		elseif in_entry and current and trimmed:find("^enabled%s*=") then
			current.enabled = trimmed:match("true") ~= nil
		end
	end
	-- Flush last entry (handles file with no trailing newline)
	if current and #current.cmd > 0 then
		table.insert(result, current)
	end
	return result
end

-- ----------------------------------------------------------------
-- startup.sh generation
-- ----------------------------------------------------------------

local function save_entries_sh(list)
	local lines = {
		"#!/bin/bash",
		"# startup.sh — managed by Niello Startup Manager",
		"# Edit entries via the Noctalia panel, not by hand.",
		"",
	}
	for _, e in ipairs(list) do
		if not e.enabled then
			table.insert(lines, "# " .. table.concat(e.cmd, " "))
		else
			table.insert(lines, table.concat(e.cmd, " "))
		end
	end
	write_file(SHELL_SCRIPT, table.concat(lines, "\n") .. "\n")
end

local function save_entries(list)
	save_entries_toml(list)
	save_entries_sh(list)
end

local function load_entries()
	return load_entries_toml()
end

-- ----------------------------------------------------------------
-- niri reload
-- ----------------------------------------------------------------

local function reload_niri()
	noctalia.runSync({ "niri", "msg", "action", "load-config-file" })
end

-- ----------------------------------------------------------------
-- Entry operations
-- ----------------------------------------------------------------

local function do_add()
	local cmd_str = new_cmd:gsub("^%s+", ""):gsub("%s+$", "")
	local args_str = new_args:gsub("^%s+", ""):gsub("%s+$", "")
	if cmd_str == "" then
		set_status(false, "Command cannot be empty.")
		return
	end

	local full = cmd_str .. (args_str ~= "" and " " .. args_str or "")
	local cmd_list = {}
	for token in full:gmatch("%S+") do table.insert(cmd_list, token) end
	if #cmd_list == 0 then cmd_list = { full } end

	table.insert(entries, { cmd = cmd_list, enabled = true })
	save_entries(entries)

	new_cmd = ""
	new_args = ""
	show_add_form = false

	set_status(true, "Entry added. Reloading niri…")
	reload_niri()

	local count = 0
	for _, e in ipairs(entries) do if e.enabled then count = count + 1 end end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function do_run(i)
	if i < 1 or i > #entries then return end
	local e = entries[i]
	local cmd_str = table.concat(e.cmd, " ")
	local h = io.popen("bash -c " .. "'" .. cmd_str:gsub("'", "'\\''") .. "' 2>&1")
	local out = h:read("*a")
	h:close()
	set_status(true, "Ran: " .. cmd_str)
end

local function do_delete(i)
	if i < 1 or i > #entries then return end
	table.remove(entries, i)
	save_entries(entries)
	set_status(true, "Entry deleted. Reloading niri…")
	reload_niri()

	local count = 0
	for _, e in ipairs(entries) do if e.enabled then count = count + 1 end end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function do_toggle(i)
	if i < 1 or i > #entries then return end
	entries[i].enabled = not entries[i].enabled
	save_entries(entries)
	reload_niri()

	local count = 0
	for _, e in ipairs(entries) do if e.enabled then count = count + 1 end end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function apply_edit()
	if edit_index == nil then return end
	local cmd_str = edit_cmd:gsub("^%s+", ""):gsub("%s+$", "")
	local args_str = edit_args:gsub("^%s+", ""):gsub("%s+$", "")
	if cmd_str == "" then
		set_status(false, "Command cannot be empty.")
		return
	end

	local full = cmd_str .. (args_str ~= "" and " " .. args_str or "")
	local cmd_list = {}
	for token in full:gmatch("%S+") do table.insert(cmd_list, token) end
	if #cmd_list == 0 then cmd_list = { full } end

	entries[edit_index].cmd = cmd_list
	save_entries(entries)

	edit_index = nil
	edit_cmd = ""
	edit_args = ""

	set_status(true, "Entry updated. Reloading niri…")
	reload_niri()
end

-- ----------------------------------------------------------------
-- UI
-- ----------------------------------------------------------------

local function entry_rows()
	local rows = {}
	for i, e in ipairs(entries) do
		local cmd_str = table.concat(e.cmd, " ")
		local toggle_row = ui.row({ gap = 8, align = "center", flexGrow = 1 }, {
			ui.toggle({
				checked = e.enabled,
				enabled = (edit_index == nil),
				onChange = function()
					do_toggle(i)
					render()
				end,
			}),
			ui.label({
				text = cmd_str,
				color = e.enabled and "on_surface" or "on_surface_variant",
				fontWeight = e.enabled and "normal" or "thin",
				flexGrow = 1,
				maxWidth = 310,
				wrap = true,
			}),
		})
		local actions = ui.row({ gap = 4 }, {
			ui.button({
				text = "Run",
				variant = "outline",
				controlSize = "sm",
				enabled = (edit_index == nil),
				onClick = function()
					do_run(i)
				end,
			}),
			ui.button({
				text = "Edit",
				variant = "outline",
				controlSize = "sm",
				enabled = (edit_index == nil),
				onClick = function()
					edit_index = i
					edit_cmd = entries[i].cmd[1] or ""
					edit_args = table.concat(entries[i].cmd, " ", 2)
					render()
				end,
			}),
			ui.button({
				text = "Delete",
				variant = "destructive",
				controlSize = "sm",
				enabled = (edit_index == nil),
				onClick = function()
					do_delete(i)
					render()
				end,
			}),
		})
		table.insert(rows, ui.column({
			gap = 4,
			padding = 8,
			fill = e.enabled and "surface_variant" or "surface",
			radius = 6,
		}, {
			ui.row({ gap = 8, align = "center" }, { toggle_row, actions }),
		}))
	end
	return rows
end

local function add_form()
	if not show_add_form then
		return ui.button({
			text = "Add entry",
			variant = "primary",
			enabled = (edit_index == nil),
			onClick = function()
				show_add_form = true
				render()
			end,
		})
	end
	return ui.column({
		gap = 8,
		padding = 12,
		radius = 8,
		flexGrow = 1,
	}, {
		ui.label({ text = "New startup entry", fontWeight = "medium" }),
		ui.input({
			value = new_cmd,
			placeholder = "Program (e.g. waybar)",
			flexGrow = 1,
			onChange = function(val) new_cmd = val end,
		}),
		ui.input({
			value = new_args,
			placeholder = "Arguments (e.g. -c config.json)",
			flexGrow = 1,
			onChange = function(val) new_args = val end,
		}),
		ui.row({ gap = 8 }, {
			ui.button({
				text = "Add",
				variant = "primary",
				onClick = function()
					do_add()
					show_add_form = false
					render()
				end,
			}),
			ui.button({
				text = "Cancel",
				variant = "outline",
				onClick = function()
					show_add_form = false
					new_cmd = ""
					new_args = ""
					render()
				end,
			}),
		}),
	})
end

local function edit_form()
	if edit_index == nil then return nil end
	return ui.column({
		gap = 8,
		padding = 12,
		radius = 8,
		flexGrow = 1,
	}, {
		ui.label({ text = "Edit entry", fontWeight = "medium" }),
		ui.input({
			value = edit_cmd,
			placeholder = "Program",
			flexGrow = 1,
			onChange = function(val) edit_cmd = val end,
		}),
		ui.input({
			value = edit_args,
			placeholder = "Arguments",
			flexGrow = 1,
			onChange = function(val) edit_args = val end,
		}),
		ui.row({ gap = 8 }, {
			ui.button({
				text = "Apply",
				variant = "primary",
				enabled = edit_cmd ~= "",
				onClick = function()
					apply_edit()
					render()
				end,
			}),
			ui.button({
				text = "Cancel",
				variant = "outline",
				onClick = function()
					edit_index = nil
					edit_cmd = ""
					edit_args = ""
					render()
				end,
			}),
		}),
	})
end

local function status_row()
	if status_msg == "" then return nil end
	return ui.label({
		text = status_msg,
		color = status_ok and "primary" or "destructive",
		fontSize = 12,
	})
end

-- ----------------------------------------------------------------
-- Render
-- ----------------------------------------------------------------

function render()
	local toml_path = STARTUP_TOML or "(not set)"
	local body = {
		ui.label({ text = "Niri Startup Manager", fontWeight = "bold", fontSize = 16 }),
		ui.label({
			text = "toml: " .. toml_path,
			color = "on_surface_variant",
			fontSize = 9,
		}),
		ui.label({
			text = niri_configured and "niri config: ok" or "niri config: adding spawn line…",
			color = niri_configured and "on_surface_variant" or "destructive",
			fontSize = 12,
		}),
		ui.label({
			text = #entries .. " entries | toml: startup_entries.toml",
			color = "on_surface_variant",
			fontSize = 10,
		}),
		ui.separator({}),
		add_form(),
	}

	local ef = edit_form()
	if ef then table.insert(body, ef) end

	local sr = status_row()
	if sr then table.insert(body, sr) end

	local rows = entry_rows()
	if #rows == 0 then
		table.insert(body, ui.label({
			text = "No startup entries yet. Click Add entry above.",
			color = "on_surface_variant",
			fontSize = 12,
		}))
	else
		for _, r in ipairs(rows) do table.insert(body, r) end
	end

	panel.render(ui.column({
		padding = 20,
		gap = 12,
	}, body))
end

-- ----------------------------------------------------------------
-- Callbacks
-- ----------------------------------------------------------------

function onOpen(_context)
	local home = noctalia.expandPath("~")
	if home == nil or home == "" then
		home = "/var/home/gabriel"
	end
	SHELL_SCRIPT = home .. "/.config/niri/startup.sh"
	STARTUP_TOML = home .. "/.config/niri/startup_entries.toml"
	CONFIG_KDL = home .. "/.config/niri/config.kdl"

	entries = load_entries()
	set_status(true, "Loaded " .. #entries .. " entries from startup_entries.toml")
	niri_configured = has_spawn_line()
	if not niri_configured then
		add_spawn_line()
		niri_configured = true
		set_status(true, "Added startup.sh spawn line to niri config.")
	end

	local count = 0
	for _, e in ipairs(entries) do if e.enabled then count = count + 1 end end
	noctalia.state.set(ENTRY_COUNT_KEY, count)

	status_msg = ""
	status_ok = true
	show_add_form = false
	edit_index = nil
	render()
end

function onClose()
end
