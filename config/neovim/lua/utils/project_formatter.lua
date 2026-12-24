local file_utils = require("utils.file")

local M = {}

---@type table<string, boolean>
local warned = {}

---@param path string
---@param message string
local function warn_once(path, message)
	if warned[path] then
		return
	end
	warned[path] = true
	vim.notify(message, vim.log.levels.WARN)
end

---@param path string
---@return string|nil
local function read_file(path)
	local fd = io.open(path, "r")
	if not fd then
		return nil
	end
	local content = fd:read("*a")
	fd:close()
	return content
end

---@param path string
---@return table|nil
local function read_json(path)
	local content = read_file(path)
	if not content then
		return nil
	end
	local ok, decoded = pcall(vim.json.decode, content)
	if not ok or type(decoded) ~= "table" then
		return nil
	end
	return decoded
end

---@param dir string
---@param name string
---@return boolean
local function has_file(dir, name)
	return vim.loop.fs_stat(dir .. "/" .. name) ~= nil
end

---@param dir string
---@param names string[]
---@return boolean
local function has_any_file(dir, names)
	for _, name in ipairs(names) do
		if has_file(dir, name) then
			return true
		end
	end
	return false
end

---@param dir string
---@param filename string
---@param section string
---@return boolean
local function has_section(dir, filename, section)
	local content = read_file(dir .. "/" .. filename)
	if not content then
		return false
	end
	for _, line in ipairs(vim.split(content, "\n", { plain = true })) do
		local without_comment = vim.trim(line:gsub("#.*$", ""))
		if without_comment == section then
			return true
		end
	end
	return false
end

---@param dir string
---@param name string
---@return boolean
local function package_has_dependency(dir, name)
	local data = read_json(dir .. "/package.json")
	if not data then
		return false
	end
	for _, field in ipairs({ "dependencies", "devDependencies" }) do
		local dependencies = data[field]
		if type(dependencies) == "table" and dependencies[name] ~= nil then
			return true
		end
	end
	return false
end

---@param dir string
---@return boolean
local function package_has_prettier_key(dir)
	local data = read_json(dir .. "/package.json")
	return data ~= nil and data.prettier ~= nil
end

local JAVA_BUILD_FILES = { "pom.xml", "build.gradle", "build.gradle.kts" }

---@param dir string
---@param needle string
---@return boolean
local function java_build_mentions(dir, needle)
	for _, name in ipairs(JAVA_BUILD_FILES) do
		local content = read_file(dir .. "/" .. name)
		if content and content:lower():find(needle, 1, true) then
			return true
		end
	end
	return false
end

local PRETTIER_FILE_TYPES = {
	"css",
	"scss",
	"javascript",
	"json",
	"markdown",
	"typescript",
	"typescriptreact",
	"yaml",
}

local PRETTIER_CONFIG_FILES = {
	".prettierrc",
	".prettierrc.json",
	".prettierrc.yml",
	".prettierrc.yaml",
	".prettierrc.json5",
	".prettierrc.js",
	".prettierrc.cjs",
	".prettierrc.mjs",
	".prettierrc.ts",
	".prettierrc.cts",
	".prettierrc.mts",
	"prettier.config.js",
	"prettier.config.cjs",
	"prettier.config.mjs",
	"prettier.config.ts",
	"prettier.config.cts",
	"prettier.config.mts",
}

local OXFMT_CONFIG_FILES = {
	".oxfmtrc.json",
	".oxfmtrc.jsonc",
	"oxfmt.config.ts",
	"oxfmt.config.mts",
}

local PRETTIER_CONFIG_MARKERS =
	vim.list_extend(vim.deepcopy(PRETTIER_CONFIG_FILES), { "package.json" })

---@class ProjectFormatterRule
---@field filetypes string[]
---@field formatters string[]
---@field markers string[]
---@field check fun(dir: string): boolean

---@type ProjectFormatterRule[]
local RULES = {
	-- JavaScript / TypeScript / markup group
	{
		filetypes = {
			"javascript",
			"typescript",
			"typescriptreact",
			"json",
			"css",
		},
		formatters = { "biome" },
		markers = { "biome.json", "biome.jsonc" },
		check = function(dir)
			return has_any_file(dir, { "biome.json", "biome.jsonc" })
		end,
	},
	{
		filetypes = PRETTIER_FILE_TYPES,
		formatters = { "oxfmt" },
		markers = OXFMT_CONFIG_FILES,
		check = function(dir)
			return has_any_file(dir, OXFMT_CONFIG_FILES)
		end,
	},
	{
		filetypes = {
			"javascript",
			"typescript",
			"typescriptreact",
			"json",
			"markdown",
			"yaml",
		},
		formatters = { "dprint" },
		markers = { "dprint.json", "dprint.jsonc", ".dprint.json" },
		check = function(dir)
			return has_any_file(
				dir,
				{ "dprint.json", "dprint.jsonc", ".dprint.json" }
			)
		end,
	},
	{
		filetypes = {
			"javascript",
			"typescript",
			"typescriptreact",
			"json",
			"markdown",
		},
		formatters = { "deno_fmt" },
		markers = { "deno.json", "deno.jsonc" },
		check = function(dir)
			return has_any_file(dir, { "deno.json", "deno.jsonc" })
		end,
	},
	{
		filetypes = PRETTIER_FILE_TYPES,
		formatters = { "prettier" },
		markers = PRETTIER_CONFIG_MARKERS,
		check = function(dir)
			return has_any_file(dir, PRETTIER_CONFIG_FILES)
				or package_has_prettier_key(dir)
		end,
	},
	{
		filetypes = {
			"javascript",
			"typescript",
			"typescriptreact",
			"json",
			"css",
		},
		formatters = { "biome" },
		markers = { "package.json" },
		check = function(dir)
			return package_has_dependency(dir, "@biomejs/biome")
		end,
	},
	{
		filetypes = PRETTIER_FILE_TYPES,
		formatters = { "oxfmt" },
		markers = { "package.json" },
		check = function(dir)
			return package_has_dependency(dir, "oxfmt")
		end,
	},
	{
		filetypes = {
			"javascript",
			"typescript",
			"typescriptreact",
			"json",
			"markdown",
			"yaml",
		},
		formatters = { "dprint" },
		markers = { "package.json" },
		check = function(dir)
			return package_has_dependency(dir, "dprint")
		end,
	},
	{
		filetypes = PRETTIER_FILE_TYPES,
		formatters = { "prettier" },
		markers = { "package.json" },
		check = function(dir)
			return package_has_dependency(dir, "prettier")
		end,
	},

	-- Python
	{
		filetypes = { "python" },
		formatters = { "ruff_organize_imports", "ruff_format" },
		markers = { "pyproject.toml" },
		check = function(dir)
			return has_section(dir, "pyproject.toml", "[tool.ruff.format]")
		end,
	},
	{
		filetypes = { "python" },
		formatters = { "black" },
		markers = { "pyproject.toml" },
		check = function(dir)
			return has_section(dir, "pyproject.toml", "[tool.black]")
		end,
	},
	{
		filetypes = { "python" },
		formatters = { "ruff_organize_imports", "ruff_format" },
		markers = { "ruff.toml", ".ruff.toml", "pyproject.toml" },
		check = function(dir)
			return has_any_file(dir, { "ruff.toml", ".ruff.toml" })
				or has_section(dir, "pyproject.toml", "[tool.ruff]")
		end,
	},

	-- Lua
	{
		filetypes = { "lua" },
		formatters = { "stylua" },
		markers = { "stylua.toml", ".stylua.toml" },
		check = function(dir)
			return has_any_file(dir, { "stylua.toml", ".stylua.toml" })
		end,
	},
	{
		filetypes = { "lua" },
		formatters = { "lua-format" },
		markers = { ".lua-format" },
		check = function(dir)
			return has_file(dir, ".lua-format")
		end,
	},

	-- Go
	{
		filetypes = { "go" },
		formatters = { "golangci-lint" },
		markers = {
			".golangci.yml",
			".golangci.yaml",
			".golangci.toml",
			".golangci.json",
		},
		check = function(dir)
			return has_any_file(dir, {
				".golangci.yml",
				".golangci.yaml",
				".golangci.toml",
				".golangci.json",
			})
		end,
	},

	-- Java
	{
		filetypes = { "java" },
		formatters = { "palantir-java-format" },
		markers = JAVA_BUILD_FILES,
		check = function(dir)
			return java_build_mentions(dir, "palantir-java-format")
		end,
	},
	{
		filetypes = { "java" },
		formatters = { "google-java-format" },
		markers = JAVA_BUILD_FILES,
		check = function(dir)
			return java_build_mentions(dir, "google-java-format")
		end,
	},

	-- SQL
	{
		filetypes = { "sql" },
		formatters = { "sqruff" },
		markers = { ".sqruff", ".sqruff.ini", "sqruff.toml", "pyproject.toml" },
		check = function(dir)
			return has_any_file(
				dir,
				{ ".sqruff", ".sqruff.ini", "sqruff.toml" }
			) or has_section(dir, "pyproject.toml", "[tool.sqruff]")
		end,
	},
	{
		filetypes = { "sql" },
		formatters = { "sqlfluff" },
		markers = { ".sqlfluff", "pyproject.toml", "setup.cfg" },
		check = function(dir)
			return has_file(dir, ".sqlfluff")
				or has_section(dir, "pyproject.toml", "[tool.sqlfluff]")
				or has_section(dir, "setup.cfg", "[sqlfluff]")
		end,
	},
}

---@type table<string, ProjectFormatterRule[]>
local RULES_BY_FT = {}
for _, rule in ipairs(RULES) do
	for _, filetype in ipairs(rule.filetypes) do
		if not RULES_BY_FT[filetype] then
			RULES_BY_FT[filetype] = {}
		end
		table.insert(RULES_BY_FT[filetype], rule)
	end
end

---@param dir string
---@param filetype string
---@return string[]|nil
local function detect_markers(dir, filetype)
	local rules = RULES_BY_FT[filetype]
	if not rules then
		return nil
	end

	local markers = {}
	local seen = {}
	for _, rule in ipairs(rules) do
		for _, marker in ipairs(rule.markers) do
			if not seen[marker] then
				seen[marker] = true
				table.insert(markers, marker)
			end
		end
	end

	local current_dir = dir
	while true do
		local found = file_utils.find_nearest_dir(current_dir, markers)
		if not found then
			return nil
		end
		for _, rule in ipairs(rules) do
			if rule.check(found) then
				return vim.deepcopy(rule.formatters)
			end
		end
		local parent = vim.fn.fnamemodify(found, ":h")
		if parent == found then
			return nil
		end
		current_dir = parent
	end
end

---@param value any
---@return string[]|nil
local function normalize_override(value)
	if type(value) == "string" then
		if value == "" then
			return nil
		end
		return { value }
	end
	if type(value) ~= "table" then
		return nil
	end

	local result = {}
	local count = 0
	for key, entry in pairs(value) do
		if type(key) ~= "number" or type(entry) ~= "string" or entry == "" then
			return nil
		end
		result[key] = entry
		count = count + 1
	end
	if count == 0 or count ~= #result then
		return nil
	end
	for i = 1, count do
		if result[i] == nil then
			return nil
		end
	end
	return result
end

---@param path string
---@param filetype string
---@return string[]|nil, string|nil
local function read_override(path, filetype)
	local content = read_file(path)
	if not content then
		return nil, ("Could not read %s"):format(path)
	end
	local ok, decoded = pcall(vim.json.decode, content)
	if not ok or type(decoded) ~= "table" then
		return nil, ("Invalid JSON in %s"):format(path)
	end
	local value = decoded[filetype]
	if value == nil then
		return nil, nil
	end
	local formatters = normalize_override(value)
	if not formatters then
		return nil,
			("Invalid formatter value for '%s' in %s"):format(filetype, path)
	end
	return formatters
end

---@param start_dir string
---@param filetype string
---@return string[]|nil
local function detect_override(start_dir, filetype)
	local home_dir = os.getenv("HOME")
	local current_dir = vim.fs.normalize(start_dir)

	while
		current_dir ~= home_dir
		and current_dir ~= "/"
		and current_dir ~= ""
		and current_dir ~= "."
	do
		local override_path = current_dir .. "/.nvim-format.json"
		if vim.loop.fs_stat(override_path) then
			local formatters, warn_message =
				read_override(override_path, filetype)
			if formatters then
				return formatters
			end
			if warn_message then
				warn_once(override_path, warn_message)
			end
		end

		local parent = vim.fn.fnamemodify(current_dir, ":h")
		if parent == current_dir then
			break
		end
		current_dir = parent
	end

	return nil
end

---@param bufnr integer
---@return string|nil
local function buffer_path(bufnr)
	local path = vim.api.nvim_buf_get_name(bufnr)
	if path == "" or path:match("^[%a][%w+.-]*://") then
		return nil
	end
	return path
end

---@param bufnr integer
---@param filetype string
---@return string[]|nil
function M.detect(bufnr, filetype)
	local path = buffer_path(bufnr)
	if not path then
		return nil
	end

	local dir = vim.fn.fnamemodify(path, ":h")
	return detect_override(dir, filetype) or detect_markers(dir, filetype)
end

return M
