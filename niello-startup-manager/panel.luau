--!nonstrict
-- v1.0.8 debug panel - local functions defined BEFORE use

-- Forward-declared so onOpen can reference them
local has_include, add_include, write_file, read_file

function render()
	panel.render(ui.column({ gap = 8, padding = 20 }, {
		ui.label({ text = "v1.0.8 loaded", fontSize = 14 }),
		ui.label({ text = "configured=" .. tostring(configured), fontSize = 12 }),
		ui.label({ text = "STARTUP_KDL=" .. tostring(STARTUP_KDL), fontSize = 12 }),
	}))
end

function onOpen(_context)
	NIRI_CONFIG_DIR = noctalia.expandPath("~") .. "/.config/niri"
	STARTUP_KDL = NIRI_CONFIG_DIR .. "/startup.kdl"
	CONFIG_KDL = NIRI_CONFIG_DIR .. "/config.kdl"

	configured = has_include()
	render()
end

function onClose()
end

-- ----------------------------------------------------------------
-- Helpers (defined AFTER onOpen but that's fine with forward decl)
-- ----------------------------------------------------------------

local function has_include_impl()
	local content = noctalia.readFile(CONFIG_KDL)
	return content and content:find("include \"./startup.kdl\"", 1, true) ~= nil
end

local function add_include_impl()
	local content = noctalia.readFile(CONFIG_KDL) or ""
	local lines = {}
	for line in content:gmatch("[^\n]*") do table.insert(lines, line) end
	local first_real = nil
	for i, line in ipairs(lines) do
		local s = line:match("^%s*(.*)$")
		if s and s ~= "" and not s:find("^//") and not s:find("^/%-") then
			first_real = i
			break
		end
	end
	if first_real then
		table.insert(lines, first_real, "include \"./startup.kdl\"")
	else
		table.insert(lines, "include \"./startup.kdl\"")
	end
	noctalia.writeFile(CONFIG_KDL, table.concat(lines, "\n") .. "\n")
end

local function write_file_impl(path, content)
	if content == "" or content == nil then
		noctalia.removeFile(path)
	else
		noctalia.writeFile(path, content)
	end
end

local function read_file_impl(path)
	local c = noctalia.readFile(path)
	return c or ""
end

-- Assign to forward-declared names
has_include = has_include_impl
add_include = add_include_impl
write_file = write_file_impl
read_file = read_file_impl
