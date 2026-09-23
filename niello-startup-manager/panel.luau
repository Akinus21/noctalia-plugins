--!nonstrict
-- Niello Startup Manager: control panel.
--
-- Manages spawn-at-startup entries in ~/.config/niri/startup.kdl.
-- Creates startup.kdl if missing, adds the include directive to config.kdl
-- if not present, and reloads niri after changes.
--
-- Entry format in startup.kdl:
--   spawn-at-startup "program" "arg1" "arg2"
-- or for shell commands:
--   spawn-sh-at-startup "shell command"

local ENTRY_COUNT_KEY = "entry_count"

-- Paths
local NIRI_CONFIG_DIR = noctalia.expandPath("~/.config/niri")
local STARTUP_KDL = NIRI_CONFIG_DIR .. "/startup.kdl"
local CONFIG_KDL = NIRI_CONFIG_DIR .. "/config.kdl"
local INCLUDE_LINE = "include \"./startup.kdl\""

-- State
local entries = {}       -- { { cmd = {"program","arg"}, shell = bool, enabled = bool, raw = "" }, ... }
local niri_configured = false
local show_add_shell = false
local new_cmd = ""
local new_args = ""
local new_shell = false
local edit_index = nil   -- nil means not editing; index into entries if editing
local edit_cmd = ""
local edit_args = ""
local edit_shell = false
local status_msg = ""
local status_ok = true
local busy = false

local function tr(path)
	return noctalia.tr(path) or path
end

local function set_status(ok, msg)
	status_ok = ok
	status_msg = msg
end

-- ----------------------------------------------------------------
-- File I/O helpers
-- ----------------------------------------------------------------

-- Read the full contents of a file, returning "" if missing.
local function read_file(path)
	local content = noctalia.readFile(path)
	return content or ""
end

-- Write contents to a file. If empty string, remove the file.
local function write_file(path, content)
	if content == "" or content == nil then
		noctalia.removeFile(path)
	else
		noctalia.writeFile(path, content)
	end
end

-- ----------------------------------------------------------------
-- startup.kdl parsing
-- ----------------------------------------------------------------

-- Parse a single spawn(-sh)-at-startup line into { cmd, shell, enabled, raw }.
-- enabled = false if the line is commented out.
local function parse_entry(line)
	local raw = line
	-- Strip leading whitespace
	local trimmed = line:match("^%s*(.*)$")
	if trimmed == "" or trimmed == nil then
		return nil
	end

	local enabled = true
	-- Check for commented-out entry
	if trimmed:find("^%s*//") or trimmed:find("^%s*/%-") then
		-- Try to extract the actual command from commented lines
		local commented = trimmed:match("^%s*//%s*(.*)$") or trimmed:match("^%s*/%-%s*(.*)$")
		if commented then
			trimmed = commented
			enabled = false
		else
			return nil
		end
	end

	-- Match spawn-at-startup or spawn-sh-at-startup
	local shell = false
	local args_str = ""

	if trimmed:find("^spawn%-sh%-at%-startup%s") then
		shell = true
		args_str = trimmed:gsub("^spawn%-sh%-at%-startup%s+", ""):gsub("%s+$", "")
	elseif trimmed:find("^spawn%-at%-startup%s") then
		shell = false
		args_str = trimmed:gsub("^spawn%-at%-startup%s+", ""):gsub("%s+$", "")
	else
		return nil
	end

	if args_str == "" then
		return nil
	end

	-- Split args_str into individual quoted strings
	local cmd = {}
	for arg in args_str:gmatch('"([^"]*)"') do
		table.insert(cmd, arg)
	end

	-- If we couldn't parse quoted args, treat the whole thing as one arg (the program)
	if #cmd == 0 then
		cmd = { args_str }
	end

	return { cmd = cmd, shell = shell, enabled = enabled, raw = raw }
end

-- Serialize a parsed entry back to KDL.
local function serialize_entry(e)
	local prefix = e.shell and "spawn-sh-at-startup" or "spawn-at-startup"
	local args_str = ""
	for i, arg in ipairs(e.cmd) do
		-- Quote each arg, escaping double quotes inside
		local escaped = arg:gsub('"', '\\"')
		args_str = args_str .. "\"" .. escaped .. "\""
		if i < #e.cmd then
			args_str = args_str .. " "
		end
	end
	local line = prefix .. " " .. args_str
	if not e.enabled then
		return "// " .. line
	else
		return line
	end
end

-- Load entries from startup.kdl.
local function load_entries()
	local content = read_file(STARTUP_KDL)
	if content == "" then
		return {}
	end

	local result = {}
	for _, line in ipairs(content:split("\n")) do
		local entry = parse_entry(line)
		if entry then
			table.insert(result, entry)
		end
	end
	return result
end

-- Save all entries to startup.kdl.
local function save_entries(list)
	local lines = {}
	for _, e in ipairs(list) do
		table.insert(lines, serialize_entry(e))
	end
	local content = table.concat(lines, "\n")
	-- Always end with a trailing newline
	if content ~= "" then
		content = content .. "\n"
	end
	write_file(STARTUP_KDL, content)
end

-- ----------------------------------------------------------------
-- config.kdl include management
-- ----------------------------------------------------------------

-- Check whether config.kdl already contains the startup.kdl include.
local function has_include()
	local content = read_file(CONFIG_KDL)
	if content == "" then
		return false
	end
	-- Normalize: strip comments and whitespace, check for the include
	local normalized = content:gsub("//[^\n]*\n", ""):gsub("/%-[^%]]*%]-/", ""):gsub("%s+", " ")
	-- Also check raw content since include is insensitive to most variations
	return content:find(INCLUDE_LINE, 1, true) ~= nil
end

-- Add the include directive to config.kdl before the first non-comment,
-- non-empty line (or at the top), so it appears early in the file.
local function add_include()
	local content = read_file(CONFIG_KDL)
	if content == "" then
		-- Create a minimal config with the include
		write_file(CONFIG_KDL, INCLUDE_LINE .. "\n")
		return
	end

	-- Find the first non-comment, non-empty line
	local first_line_idx = nil
	for i, line in ipairs(content:split("\n")) do
		local stripped = line:match("^%s*(.*)$")
		if stripped and stripped ~= "" and not stripped:find("^//") and not stripped:find("^/%-") then
			first_line_idx = i
			break
		end
	end

	if first_line_idx then
		local lines = content:split("\n")
		table.insert(lines, first_line_idx, INCLUDE_LINE)
		write_file(CONFIG_KDL, table.concat(lines, "\n") .. "\n")
	else
		-- File is all comments/empty — just prepend
		write_file(CONFIG_KDL, INCLUDE_LINE .. "\n" .. content)
	end
end

-- ----------------------------------------------------------------
-- niri reload
-- ----------------------------------------------------------------

local function reload_niri()
	-- Try the socket-based reload first, fall back to CLI
	local result = noctalia.runSync({
		"niri", "msg", "action", "load-config-file"
	})
	if result == nil or result.exitCode ~= 0 then
		-- Try without msg prefix
		noctalia.runSync({ "niri", "msg", "--", "action", "load-config-file" })
	end
end

-- ----------------------------------------------------------------
-- Entry management
-- ----------------------------------------------------------------

local function add_entry()
	local cmd_str = new_cmd:gsub("^%s+", ""):gsub("%s+$", "")
	local args_str = new_args:gsub("^%s+", ""):gsub("%s+$", "")

	if cmd_str == "" then
		set_status(false, "Command cannot be empty.")
		return
	end

	local cmd_list = {}
	-- Split args by whitespace, respecting quotes
	local full_str = cmd_str .. (args_str ~= "" and " " .. args_str or "")
	for arg in full_str:gmatch('"([^"]*)"') do
		table.insert(cmd_list, arg)
	end
	if #cmd_list == 0 then
		cmd_list = { full_str }
	end

	local entry = {
		cmd = cmd_list,
		shell = new_shell,
		enabled = true,
	}
	table.insert(entries, entry)
	save_entries(entries)

	new_cmd = ""
	new_args = ""
	new_shell = false
	show_add_shell = false
	set_status(true, "Entry added. Reloading niri…")
	busy = true

	reload_niri()

	local count = 0
	for _, e in ipairs(entries) do
		if e.enabled then
			count = count + 1
		end
	end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function delete_entry(index)
	if index < 1 or index > #entries then
		return
	end
	local removed = entries[index]
	table.remove(entries, index)
	save_entries(entries)
	set_status(true, "Entry deleted. Reloading niri…")
	busy = true
	reload_niri()

	local count = 0
	for _, e in ipairs(entries) do
		if e.enabled then
			count = count + 1
		end
	end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function toggle_entry(index)
	if index < 1 or index > #entries then
		return
	end
	entries[index].enabled = not entries[index].enabled
	save_entries(entries)
	set_status(true, "Entry " .. (entries[index].enabled and "enabled" or "disabled") .. ". Reloading niri…")
	busy = true
	reload_niri()

	local count = 0
	for _, e in ipairs(entries) do
		if e.enabled then
			count = count + 1
		end
	end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function start_edit(index)
	if index < 1 or index > #entries then
		return
	end
	edit_index = index
	edit_cmd = entries[index].cmd[1] or ""
	edit_args = table.concat(entries[index].cmd, " ", 2)
	edit_shell = entries[index].shell
end

local function apply_edit()
	if edit_index == nil then
		return
	end
	local cmd_str = edit_cmd:gsub("^%s+", ""):gsub("%s+$", "")
	local args_str = edit_args:gsub("^%s+", ""):gsub("%s+$", "")

	if cmd_str == "" then
		set_status(false, "Command cannot be empty.")
		return
	end

	local cmd_list = {}
	local full_str = cmd_str .. (args_str ~= "" and " " .. args_str or "")
	for arg in full_str:gmatch('"([^"]*)"') do
		table.insert(cmd_list, arg)
	end
	if #cmd_list == 0 then
		cmd_list = { full_str }
	end

	entries[edit_index].cmd = cmd_list
	entries[edit_index].shell = edit_shell
	save_entries(entries)

	edit_index = nil
	edit_cmd = ""
	edit_args = ""
	edit_shell = false
	set_status(true, "Entry updated. Reloading niri…")
	busy = true
	reload_niri()
end

local function cancel_edit()
	edit_index = nil
	edit_cmd = ""
	edit_args = ""
	edit_shell = false
end

-- ----------------------------------------------------------------
-- UI
-- ----------------------------------------------------------------

local function entry_rows()
	local rows = {}
	for i, e in ipairs(entries) do
		local cmd_str = table.concat(e.cmd, " ")
		local shell_label = e.shell and "[sh] " or ""

		-- Enable/disable toggle
		local toggle_row = ui.row({
			gap = 8,
			align = "center",
			flexGrow = 1,
		}, {
			ui.toggle({
				checked = e.enabled,
				enabled = (edit_index == nil),
				onChange = function(val)
					if val == "true" then
						toggle_entry(i)
					else
						toggle_entry(i)
					end
				end,
			}),
			ui.label({
				text = shell_label .. cmd_str,
				color = e.enabled and "on_surface" or "on_surface_variant",
				fontWeight = e.enabled and "normal" or "thin",
				flexGrow = 1,
				maxWidth = 320,
				wrap = true,
			}),
		})

		-- Action buttons (edit / delete)
		local action_row = ui.row({
			gap = 4,
		}, {
			ui.button({
				text = "Edit",
				variant = "outline",
				controlSize = "sm",
				enabled = (edit_index == nil),
				onClick = function()
					start_edit(i)
					render()
				end,
			}),
			ui.button({
				text = "Delete",
				variant = "destructive",
				controlSize = "sm",
				enabled = (edit_index == nil),
				onClick = function()
					delete_entry(i)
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
			ui.row({
				gap = 8,
				align = "center",
			}, {
				toggle_row,
				action_row,
			}),
		}))
	end
	return rows
end

local function add_form()
	if not show_add_shell then
		return ui.column({ gap = 6 }, {
			ui.button({
				text = tr("panel.add_entry.label"),
				variant = "primary",
				enabled = (edit_index == nil),
				onClick = function()
					show_add_shell = true
					render()
				end,
			}),
		})
	end

	-- Shell vs binary toggle
	local type_toggle = ui.row({
		gap = 8,
		align = "center",
	}, {
		ui.toggle({
			checked = new_shell,
			onChange = function(val)
				new_shell = (val == "true")
				render()
			end,
		}),
		ui.label({
			text = "Run as shell command (spawn-sh-at-startup)",
			fontSize = 12,
			color = "on_surface_variant",
		}),
	})

	return ui.column({
		gap = 8,
		padding = 12,
		fill = "surface_variant",
		radius = 8,
	}, {
		ui.label({
			text = "New startup entry",
			fontWeight = "medium",
		}),
		type_toggle,
		ui.input({
			value = new_cmd,
			placeholder = "Program (e.g. waybar)",
			flexGrow = 1,
			onChange = function(val)
				new_cmd = val
			end,
		}),
		ui.input({
			value = new_args,
			placeholder = "Arguments (e.g. \"-c\" \"~/config/waybar/config.jsonc\")",
			flexGrow = 1,
			onChange = function(val)
				new_args = val
			end,
		}),
		ui.label({
			text = new_shell
				and "Example: notify-send Hello"
				else "Example: waybar  -c  /home/user/.config/waybar/config.jsonc",
			fontSize = 11,
			color = "on_surface_variant",
			wrap = true,
		}),
		ui.row({
			gap = 8,
		}, {
			ui.button({
				text = "Add",
				variant = "primary",
				enabled = new_cmd ~= "",
				onClick = function()
					add_entry()
					show_add_shell = false
					render()
				end,
			}),
			ui.button({
				text = "Cancel",
				variant = "outline",
				onClick = function()
					show_add_shell = false
					new_cmd = ""
					new_args = ""
					new_shell = false
					render()
				end,
			}),
		}),
	})
end

local function edit_form()
	if edit_index == nil then
		return nil
	end
	return ui.column({
		gap = 8,
		padding = 12,
		fill = "primary",
		radius = 8,
	}, {
		ui.label({
			text = "Edit entry",
			fontWeight = "medium",
		}),
		ui.row({
			gap = 8,
			align = "center",
		}, {
			ui.toggle({
				checked = edit_shell,
				onChange = function(val)
					edit_shell = (val == "true")
					render()
				end,
			}),
			ui.label({
				text = "Shell command",
				fontSize = 12,
				color = "on_surface_variant",
			}),
		}),
		ui.input({
			value = edit_cmd,
			placeholder = "Program",
			flexGrow = 1,
			onChange = function(val)
				edit_cmd = val
			end,
		}),
		ui.input({
			value = edit_args,
			placeholder = "Arguments",
			flexGrow = 1,
			onChange = function(val)
				edit_args = val
			end,
		}),
		ui.row({
			gap = 8,
		}, {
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
					cancel_edit()
					render()
				end,
			}),
		}),
	})
end

local function status_row()
	if status_msg == "" then
		return nil
	end
	return ui.label({
		text = status_msg,
		color = status_ok and "primary" or "destructive",
		fontSize = 12,
	})
end

function render()
	local body_children = {
		ui.label({
			text = "Niri Startup Manager",
			fontWeight = "bold",
			fontSize = 16,
		}),
		ui.label({
			text = niri_configured and "startup.kdl is included in niri config."
				or "niri config does not yet include startup.kdl.",
			color = niri_configured and "on_surface_variant" or "destructive",
			fontSize = 12,
			wrap = true,
		}),
		ui.separator({}),
	}

	-- Add form
	table.insert(body_children, add_form())

	-- Edit form
	local ef = edit_form()
	if ef then
		table.insert(body_children, ef)
	end

	-- Status
	local sr = status_row()
	if sr then
		table.insert(body_children, sr)
	end

	-- Entry list
	local rows = entry_rows()
	if #rows == 0 then
		table.insert(body_children, ui.label({
			text = "No startup entries. Click Add Entry above.",
			color = "on_surface_variant",
			fontSize = 12,
		}))
	else
		for _, row in ipairs(rows) do
			table.insert(body_children, row)
		end
	end

	panel.render(ui.scroll({
		padding = 20,
		gap = 12,
		stickToBottom = false,
	}, body_children))
end

-- ----------------------------------------------------------------
-- Callbacks
-- ----------------------------------------------------------------

function onOpen(_context)
	entries = load_entries()
	niri_configured = has_include()
	if not niri_configured then
		add_include()
		niri_configured = true
		set_status(true, "Created startup.kdl and updated niri config.")
	end

	local count = 0
	for _, e in ipairs(entries) do
		if e.enabled then
			count = count + 1
		end
	end
	noctalia.state.set(ENTRY_COUNT_KEY, count)

	busy = false
	status_msg = ""
	status_ok = true
	show_add_shell = false
	edit_index = nil
	render()
end

function onClose()
end
