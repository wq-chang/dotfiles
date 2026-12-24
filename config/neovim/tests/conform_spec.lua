--- @diagnostic disable: undefined-global, undefined-field
-- busted globals (describe/it/assert.are) are provided by the test runner at runtime.

local helpers = dofile(vim.fn.stdpath("config") .. "/tests/helpers.lua")

describe("plugins.conform", function()
	---@type string
	local root
	---@type integer[]
	local buffers
	local orig_home = os.getenv("HOME")
	local orig_conform = package.loaded["conform"]

	---@param relpath string
	---@param filetype string
	---@return integer
	local function make_buf(relpath, filetype)
		local path = root .. "/" .. relpath
		helpers.write_file(path, "")
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_name(buf, path)
		vim.bo[buf].filetype = filetype
		table.insert(buffers, buf)
		return buf
	end

	before_each(function()
		root = helpers.tmpdir()
		buffers = {}
		vim.env.HOME = orig_home
	end)

	after_each(function()
		for _, buf in ipairs(buffers) do
			if vim.api.nvim_buf_is_valid(buf) then
				vim.api.nvim_buf_delete(buf, { force = true })
			end
		end
		buffers = {}
		package.loaded["conform"] = orig_conform
		vim.env.HOME = orig_home
		vim.fn.delete(root, "rf")
	end)

	it("resolves filetypes through project detection with defaults", function()
		local captured
		package.loaded["conform"] = {
			setup = function(opts)
				captured = opts
			end,
			format = function() end,
		}

		local spec =
			dofile(vim.fn.stdpath("config") .. "/lua/plugins/conform.lua")
		spec.config()

		assert.is_table(captured.formatters_by_ft)

		local expected_defaults = {
			go = { "golangci-lint" },
			java = { "google-java-format" },
			lua = { "stylua" },
			nix = { "nixfmt" },
			python = { "ruff_organize_imports", "ruff_format" },
			sql = { "sqlfluff" },
			xml = { "xmllint" },
			css = { "prettier" },
			scss = { "prettier" },
			javascript = { "prettier" },
			json = { "prettier" },
			markdown = { "prettier" },
			typescript = { "prettier" },
			typescriptreact = { "prettier" },
			yaml = { "prettier" },
			sh = { "shfmt" },
			zsh = { "shfmt" },
		}
		for filetype, expected in pairs(expected_defaults) do
			local buf =
				make_buf("default-proj/" .. filetype .. ".txt", filetype)
			assert.are.same(expected, captured.formatters_by_ft[filetype](buf))
		end

		helpers.write_file(root .. "/biome-proj/biome.json", "{}")
		local js_biome = make_buf("biome-proj/src/main.ts", "typescript")
		assert.are.same(
			{ "biome" },
			captured.formatters_by_ft.typescript(js_biome)
		)

		helpers.write_file(
			root .. "/black-proj/pyproject.toml",
			"[tool.black]\n"
		)
		local py_black = make_buf("black-proj/app.py", "python")
		assert.are.same({ "black" }, captured.formatters_by_ft.python(py_black))
	end)
end)
