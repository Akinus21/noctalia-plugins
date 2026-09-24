--!nonstrict
-- Niello Startup Manager: control panel v1.0.9

local ENTRY_COUNT_KEY = "entry_count"
local STARTUP_KDL
local CONFIG_KDL
local INCLUDE_LINE = "include \"./startup.kdl\""

local entries = {}
local niri_configured = false
local show_add_shell = false
local new_cmd = ""
local new_args = ""
local new_shell = false
local edit_index = nil
local edit_cmd = ""
local edit_args = ""
local edit_shell = false
local status_msg = ""
local status_ok = true

local function set_status(ok, msg)
	status_ok = ok
	status_msg = msg
end

-- ----------------------------------------------------------------
-- File I/O
-- ----------------------------------------------------------------

local function read_file(path)
	return noctalia.readFile(path) or ""
end

local function write_file(path, content)
	if content == "" or content == nil then
		noctalia.removeFile(path)
	else
		noctalia.writeFile(path, content)
	end
end

-- ----------------------------------------------------------------
-- startup.kdl helpers
-- ----------------------------------------------------------------

local function parse_entry(line)
	local trimmed = line:match("^%s*(.*)$")
	if not trimmed or trimmed == "" then return nil end
	local enabled = true
	if trimmed:find("^//") or trimmed:find("^/%-") then
		local c = trimmed:match("^%s*//%s*(.*)$") or trimmed:match("^%s*/%-%s*(.*)$")
		if not c then return nil end
		trimmed = c
		enabled = false
	end
	local shell = false
	local args_str = ""
	if trimmed:find("^spawn%-sh%-at%-startup%s") then
		shell = true
		args_str = trimmed:gsub("^spawn%-sh%-at%-startup%s+", ""):gsub("%s+$", "")
	elseif trimmed:find("^spawn%-at%-startup%s") then
		args_str = trimmed:gsub("^spawn%-at%-startup%s+", ""):gsub("%s+$", "")
	else
		return nil
	end
	if args_str == "" then return nil end
	local cmd = {}
	for arg in args_str:gmatch('"([^"]*)"') do table.insert(cmd, arg) end
	if #cmd == 0 then cmd = { args_str } end
	return { cmd = cmd, shell = shell, enabled = enabled }
end

local function serialize_entry(e)
	local prefix = e.shell and "spawn-sh-at-startup" or "spawn-at-startup"
	local args_str = ""
	for i, arg in ipairs(e.cmd) do
		local esc = arg:gsub('"', '\\"')
		args_str = args_str .. "\"" .. esc .. "\""
		if i < #e.cmd then args_str = args_str .. " " end
	end
	local line = prefix .. " " .. args_str
	return e.enabled and line or ("// " .. line)
end

local function load_entries()
	local content = read_file(STARTUP_KDL)
	if content == "" then return {} end
	local result = {}
	for _, line in ipairs(content:split("\n")) do
		local e = parse_entry(line)
		if e then table.insert(result, e) end
	end
	return result
end

local function save_entries(list)
	local lines = {}
	for _, e in ipairs(list) do table.insert(lines, serialize_entry(e)) end
	write_file(STARTUP_KDL, table.concat(lines, "\n") .. "\n")
end

local function has_include()
	return read_file(CONFIG_KDL):find(INCLUDE_LINE, 1, true) ~= nil
end

local function add_include()
	local content = read_file(CONFIG_KDL)
	local lines = {}
	for l in content:gmatch("[^\n]*") do table.insert(lines, l) end
	local first_real = nil
	for i, l in ipairs(lines) do
		local s = l:match("^%s*(.*)$")
		if s and s ~= "" and not s:find("^//") and not s:find("^/%-") then
			first_real = i
			break
		end
	end
	if first_real then
		table.insert(lines, first_real, INCLUDE_LINE)
	else
		table.insert(lines, INCLUDE_LINE)
	end
	noctalia.writeFile(CONFIG_KDL, table.concat(lines, "\n") .. "\n")
end

local function startup_file_exists()
	return read_file(STARTUP_KDL) ~= ""
end

local function ensure_startup_file()
	if not startup_file_exists() then
		write_file(STARTUP_KDL, "\n")
	end
end

local function reload_niri()
	noctalia.runSync({ "niri", "msg", "action", "load-config-file" })
end

-- ----------------------------------------------------------------
-- Entry operations
-- ----------------------------------------------------------------

local function do_add_entry()
	local cmd_str = new_cmd:gsub("^%s+", ""):gsub("%s+$", "")
	local args_str = new_args:gsub("^%s+", ""):gsub("%s+$", "")
	if cmd_str == "" then
		set_status(false, "Command cannot be empty.")
		return
	end
	local full = cmd_str .. (args_str ~= "" and " " .. args_str or "")
	local cmd_list = {}
	for a in full:gmatch('"([^"]*)"') do table.insert(cmd_list, a) end
	if #cmd_list == 0 then cmd_list = { full } end
	table.insert(entries, { cmd = cmd_list, shell = new_shell, enabled = true })
	save_entries(entries)
	new_cmd = ""
	new_args = ""
	new_shell = false
	show_add_shell = false
	set_status(true, "Entry added. Reloading niri…")
	reload_niri()
	local count = 0
	for _, e in ipairs(entries) do if e.enabled then count = count + 1 end end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function do_run_entry(i)
	if i < 1 or i > #entries then return end
	local e = entries[i]
	if not e.enabled then
		set_status(false, "Cannot run disabled entry: " .. e.cmd[1])
		render()
		return
	end
	-- Always run via shell so PATH and env are available
	local cmd_str = table.concat(e.cmd, " ")
	noctalia.runAsync({ "env", "-i", "HOME=/var/home/gabriel", "PATH=/var/home/gabriel/.local/bin:/var/home/gabriel/.brew/bin:/usr/local/bin:/usr/bin:/bin", "bash", "--login", "-c", cmd_str }, function(result)
		local err = result and result.stderr or ""
		if result == nil then
			set_status(false, "Failed: " .. e.cmd[1] .. " (no result)")
		elseif result.exitCode == 0 then
			set_status(true, "Ran: " .. e.cmd[1])
		else
			err = err:gsub("\n.*", "")
			set_status(false, "Failed: " .. e.cmd[1] .. " " .. err)
		end
		render()
	end)
end

local function do_delete_entry(i)
	if i < 1 or i > #entries then return end
	table.remove(entries, i)
	save_entries(entries)
	set_status(true, "Entry deleted.")
	reload_niri()
	local count = 0
	for _, e in ipairs(entries) do if e.enabled then count = count + 1 end end
	noctalia.state.set(ENTRY_COUNT_KEY, count)
end

local function do_toggle_entry(i)
	if i < 1 or i > #entries then return end
	entries[i].enabled = not entries[i].enabled
	save_entries(entries)
	reload_niri()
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
	for a in full:gmatch('"([^"]*)"') do table.insert(cmd_list, a) end
	if #cmd_list == 0 then cmd_list = { full } end
	entries[edit_index].cmd = cmd_list
	entries[edit_index].shell = edit_shell
	save_entries(entries)
	edit_index = nil
	edit_cmd = ""
	edit_args = ""
	edit_shell = false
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
		local shell_lbl = e.shell and "[sh] " or ""
		local toggle_row = ui.row({ gap = 8, align = "center", flexGrow = 1 }, {
			ui.toggle({
				checked = e.enabled,
				enabled = (edit_index == nil),
				onChange = function()
					do_toggle_entry(i)
					render()
				end,
			}),
			ui.label({
				text = shell_lbl .. cmd_str,
				color = e.enabled and "on_surface" or "on_surface_variant",
				fontWeight = e.enabled and "normal" or "thin",
				flexGrow = 1,
				maxWidth = 300,
				wrap = true,
			}),
		})
		local actions = ui.row({ gap = 4 }, {
			ui.button({
				text = "Edit",
				variant = "outline",
				controlSize = "sm",
				enabled = (edit_index == nil),
				onClick = function()
					edit_index = i
					edit_cmd = entries[i].cmd[1] or ""
					edit_args = table.concat(entries[i].cmd, " ", 2)
					edit_shell = entries[i].shell
					render()
				end,
			}),
			ui.button({
				text = "Run",
				variant = "outline",
				controlSize = "sm",
				enabled = (edit_index == nil) and e.enabled,
				onClick = function()
					do_run_entry(i)
					render()
				end,
			}),
			ui.button({
				text = "Delete",
				variant = "destructive",
				controlSize = "sm",
				enabled = (edit_index == nil),
				onClick = function()
					do_delete_entry(i)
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
	if not show_add_shell then
		return ui.button({
			text = "Add entry",
			variant = "primary",
			enabled = (edit_index == nil),
			onClick = function()
				show_add_shell = true
				render()
			end,
		})
	end
	return ui.column({
		gap = 8,
		padding = 12,
		fill = "surface_variant",
		radius = 8,
	}, {
		ui.label({ text = "New startup entry", fontWeight = "medium" }),
		ui.row({ gap = 8, align = "center" }, {
			ui.toggle({
				checked = new_shell,
				onChange = function(val)
					new_shell = (val == "true")
					render()
				end,
			}),
			ui.label({ text = "Shell command", fontSize = 12, color = "on_surface_variant" }),
		}),
		ui.input({
			value = new_cmd,
			placeholder = "Program (e.g. waybar)",
			flexGrow = 1,
			onChange = function(val) new_cmd = val end,
		}),
		ui.input({
			value = new_args,
			placeholder = "Arguments",
			flexGrow = 1,
			onChange = function(val) new_args = val end,
		}),
		ui.row({ gap = 8 }, {
			ui.button({
				text = "Add",
				variant = "primary",
				enabled = new_cmd ~= "",
				onClick = function()
					do_add_entry()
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
	if edit_index == nil then return nil end
	return ui.column({
		gap = 8,
		padding = 12,
		fill = "primary",
		radius = 8,
	}, {
		ui.label({ text = "Edit entry", fontWeight = "medium" }),
		ui.row({ gap = 8, align = "center" }, {
			ui.toggle({
				checked = edit_shell,
				onChange = function(val)
					edit_shell = (val == "true")
					render()
				end,
			}),
			ui.label({ text = "Shell command", fontSize = 12, color = "on_surface_variant" }),
		}),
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
					edit_shell = false
					render()
				end,
			}),
		}),
	})
end

local function status_row()
	if status_msg == "" then return nil end
	return ui.label({ text = status_msg, color = status_ok and "primary" or "destructive", fontSize = 12 })
end

-- ----------------------------------------------------------------
-- Render
-- ----------------------------------------------------------------

function render()
	local body = {
		ui.label({ text = "Niri Startup Manager", fontWeight = "bold", fontSize = 16 }),
		ui.label({
			text = niri_configured and "niri config: ok" or "niri config: adding include…",
			color = niri_configured and "on_surface_variant" or "destructive",
			fontSize = 12,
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
		table.insert(body, ui.label({ text = "No startup entries yet.", color = "on_surface_variant", fontSize = 12 }))
	else
		for _, r in ipairs(rows) do table.insert(body, r) end
	end
	panel.render(ui.column({ gap = 12 }, body))
end

-- ----------------------------------------------------------------
-- Callbacks
-- ----------------------------------------------------------------

function onOpen(_context)
	local home = noctalia.expandPath("~") or "/var/home/gabriel"
	STARTUP_KDL = home .. "/.config/niri/startup.kdl"
	CONFIG_KDL = home .. "/.config/niri/config.kdl"

	entries = load_entries()
	niri_configured = has_include()
	if not niri_configured then
		add_include()
		niri_configured = true
		set_status(true, "Added startup.kdl include to niri config.")
	end

	-- Always ensure the file exists so niri doesn't crash on missing include
	ensure_startup_file()

	local count = 0
	for _, e in ipairs(entries) do if e.enabled then count = count + 1 end end
	noctalia.state.set(ENTRY_COUNT_KEY, count)

	status_msg = ""
	status_ok = true
	show_add_shell = false
	edit_index = nil
	render()
end

function onClose()
end
