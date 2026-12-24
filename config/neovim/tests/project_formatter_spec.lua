--- @diagnostic disable: undefined-global, undefined-field
-- busted globals (describe/it/assert.are) are provided by the test runner at runtime.

local helpers = dofile(vim.fn.stdpath("config") .. "/tests/helpers.lua")
local project_formatter = require("utils.project_formatter")

describe("utils.project_formatter", function()
	---@type string
	local root
	---@type integer[]
	local buffers
	local orig_home = os.getenv("HOME")
	local orig_notify = vim.notify

	local function reload()
		helpers.clear_require("utils.project_formatter")
		project_formatter = require("utils.project_formatter")
	end

	---@param relpath string
	---@param content string
	local function write(relpath, content)
		helpers.write_file(root .. "/" .. relpath, content)
	end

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

	local function configured_filetypes()
		return {
			"go",
			"java",
			"lua",
			"nix",
			"python",
			"sql",
			"xml",
			"css",
			"scss",
			"javascript",
			"json",
			"markdown",
			"typescript",
			"typescriptreact",
			"yaml",
			"sh",
			"zsh",
		}
	end

	before_each(function()
		root = helpers.tmpdir()
		buffers = {}
		vim.env.HOME = orig_home
		vim.notify = orig_notify
		reload()
	end)

	after_each(function()
		for _, buf in ipairs(buffers) do
			if vim.api.nvim_buf_is_valid(buf) then
				vim.api.nvim_buf_delete(buf, { force = true })
			end
		end
		buffers = {}
		vim.notify = orig_notify
		vim.env.HOME = orig_home
		vim.fn.delete(root, "rf")
	end)

	it(
		"returns nil for an empty project across all configured filetypes",
		function()
			local buf = make_buf("project/src/file.txt", "javascript")
			for _, filetype in ipairs(configured_filetypes()) do
				assert.is_nil(project_formatter.detect(buf, filetype))
			end
		end
	)

	it("detects biome from biome.json", function()
		write("project/biome.json", "{}")
		local buf = make_buf("project/src/main.ts", "typescript")
		assert.are.same(
			{ "biome" },
			project_formatter.detect(buf, "typescript")
		)
	end)

	it("detects oxfmt from config and package dependency", function()
		write("oxfmt-proj/.oxfmtrc.json", "{}")
		local oxfmt_buf = make_buf("oxfmt-proj/src/main.ts", "typescript")
		assert.are.same(
			{ "oxfmt" },
			project_formatter.detect(oxfmt_buf, "typescript")
		)

		local md_buf = make_buf("oxfmt-proj/README.md", "markdown")
		assert.are.same(
			{ "oxfmt" },
			project_formatter.detect(md_buf, "markdown")
		)

		write(
			"oxfmt-dep/package.json",
			'{"devDependencies": {"oxfmt": "^0.1.0"}}'
		)
		local dep_buf = make_buf("oxfmt-dep/src/main.js", "javascript")
		assert.are.same(
			{ "oxfmt" },
			project_formatter.detect(dep_buf, "javascript")
		)

		write("oxfmt-mixed/.oxfmtrc.json", "{}")
		write("oxfmt-mixed/.prettierrc", "{}")
		local mixed_buf = make_buf("oxfmt-mixed/src/main.js", "javascript")
		assert.are.same(
			{ "oxfmt" },
			project_formatter.detect(mixed_buf, "javascript")
		)
	end)

	it("detects dprint, deno, and prettier config markers", function()
		write("dprint-proj/dprint.json", "{}")
		local dprint_buf = make_buf("dprint-proj/src/main.js", "javascript")
		assert.are.same(
			{ "dprint" },
			project_formatter.detect(dprint_buf, "javascript")
		)

		write("deno-proj/deno.json", "{}")
		local deno_buf = make_buf("deno-proj/src/main.ts", "typescript")
		assert.are.same(
			{ "deno_fmt" },
			project_formatter.detect(deno_buf, "typescript")
		)

		write("prettier-proj/.prettierrc", "{}")
		local prettier_buf = make_buf("prettier-proj/src/main.ts", "typescript")
		assert.are.same(
			{ "prettier" },
			project_formatter.detect(prettier_buf, "typescript")
		)
	end)

	it("prefers the nearest project directory", function()
		write("repo/.prettierrc", "{}")
		write("repo/packages/app/biome.json", "{}")

		local ts = make_buf("repo/packages/app/src/main.ts", "typescript")
		assert.are.same({ "biome" }, project_formatter.detect(ts, "typescript"))

		local md = make_buf("repo/packages/app/README.md", "markdown")
		assert.are.same(
			{ "prettier" },
			project_formatter.detect(md, "markdown")
		)
	end)

	it(
		"prefers explicit biome config over prettier config in same directory",
		function()
			write("mixed/biome.json", "{}")
			write("mixed/.prettierrc", "{}")
			local buf = make_buf("mixed/src/main.js", "javascript")
			assert.are.same(
				{ "biome" },
				project_formatter.detect(buf, "javascript")
			)
		end
	)

	it("detects prettier from package.json key and dependencies", function()
		write("key-proj/package.json", '{"prettier": {"semi": false}}')
		local key_buf = make_buf("key-proj/src/main.js", "javascript")
		assert.are.same(
			{ "prettier" },
			project_formatter.detect(key_buf, "javascript")
		)

		write(
			"dep-proj/package.json",
			'{"devDependencies": {"prettier": "^3.0.0"}}'
		)
		local dep_buf = make_buf("dep-proj/src/main.js", "javascript")
		assert.are.same(
			{ "prettier" },
			project_formatter.detect(dep_buf, "javascript")
		)

		write(
			"biome-dep/package.json",
			'{"devDependencies": {"@biomejs/biome": "^2.0.0"}}'
		)
		local biome_buf = make_buf("biome-dep/src/main.js", "javascript")
		assert.are.same(
			{ "biome" },
			project_formatter.detect(biome_buf, "javascript")
		)
	end)

	it("ignores malformed package.json", function()
		write("broken/package.json", "{not json")
		local buf = make_buf("broken/src/main.js", "javascript")
		assert.is_nil(project_formatter.detect(buf, "javascript"))
	end)

	it("continues above a directory with non-matching package.json", function()
		write(
			"repo/package.json",
			'{"devDependencies": {"prettier": "^3.0.0"}}'
		)
		write("repo/packages/app/package.json", '{"name": "app"}')
		local buf = make_buf("repo/packages/app/src/main.js", "javascript")
		assert.are.same(
			{ "prettier" },
			project_formatter.detect(buf, "javascript")
		)
	end)

	it("detects Python formatters with the documented precedence", function()
		write("ruff-proj/pyproject.toml", "[tool.ruff]\nline-length = 88\n")
		local ruff_buf = make_buf("ruff-proj/app.py", "python")
		assert.are.same(
			{ "ruff_organize_imports", "ruff_format" },
			project_formatter.detect(ruff_buf, "python")
		)

		write(
			"black-proj/pyproject.toml",
			"[tool.ruff]\n[tool.black]\nline-length = 88\n"
		)
		local black_buf = make_buf("black-proj/app.py", "python")
		assert.are.same(
			{ "black" },
			project_formatter.detect(black_buf, "python")
		)

		write(
			"ruff-format-proj/pyproject.toml",
			"[tool.ruff]\n[tool.ruff.format]\n[tool.black]\n"
		)
		local rf_buf = make_buf("ruff-format-proj/app.py", "python")
		assert.are.same(
			{ "ruff_organize_imports", "ruff_format" },
			project_formatter.detect(rf_buf, "python")
		)

		write("ruff-toml-proj/ruff.toml", "line-length = 88\n")
		local strict_buf = make_buf("ruff-toml-proj/app.py", "python")
		assert.are.same(
			{ "ruff_organize_imports", "ruff_format" },
			project_formatter.detect(strict_buf, "python")
		)
	end)

	it("detects Lua formatter markers", function()
		write("stylua-proj/stylua.toml", "")
		local stylua_buf = make_buf("stylua-proj/init.lua", "lua")
		assert.are.same(
			{ "stylua" },
			project_formatter.detect(stylua_buf, "lua")
		)

		write("luaformat-proj/.lua-format", "")
		local lf_buf = make_buf("luaformat-proj/init.lua", "lua")
		assert.are.same(
			{ "lua-format" },
			project_formatter.detect(lf_buf, "lua")
		)
	end)

	it("detects SQL formatter markers with sqruff before sqlfluff", function()
		write("sqlfluff-proj/.sqlfluff", "[sqlfluff]\n")
		local sqlfluff_buf = make_buf("sqlfluff-proj/query.sql", "sql")
		assert.are.same(
			{ "sqlfluff" },
			project_formatter.detect(sqlfluff_buf, "sql")
		)

		write("sqruff-proj/.sqruff", "")
		local sqruff_buf = make_buf("sqruff-proj/query.sql", "sql")
		assert.are.same(
			{ "sqruff" },
			project_formatter.detect(sqruff_buf, "sql")
		)

		write("both-sql/.sqlfluff", "")
		write("both-sql/sqruff.toml", "")
		local both_buf = make_buf("both-sql/query.sql", "sql")
		assert.are.same({ "sqruff" }, project_formatter.detect(both_buf, "sql"))
	end)

	it("detects Java formatter mentions in build files", function()
		write(
			"palantir-proj/build.gradle.kts",
			'implementation("com.palantir.javaformat:palantir-java-format:2.0.0")'
		)
		local palantir_buf = make_buf("palantir-proj/src/Main.java", "java")
		assert.are.same(
			{ "palantir-java-format" },
			project_formatter.detect(palantir_buf, "java")
		)

		write(
			"google-proj/pom.xml",
			"<artifactId>google-java-format</artifactId>"
		)
		local google_buf = make_buf("google-proj/src/Main.java", "java")
		assert.are.same(
			{ "google-java-format" },
			project_formatter.detect(google_buf, "java")
		)

		write("plain-java/pom.xml", "<project></project>")
		local plain_buf = make_buf("plain-java/src/Main.java", "java")
		assert.is_nil(project_formatter.detect(plain_buf, "java"))
	end)

	it(
		"detects golangci-lint config and leaves markerless ecosystems nil",
		function()
			write("go-proj/.golangci.yml", 'version: "2"\n')
			local go_buf = make_buf("go-proj/main.go", "go")
			assert.are.same(
				{ "golangci-lint" },
				project_formatter.detect(go_buf, "go")
			)

			local nix_buf = make_buf("nix-proj/flake.nix", "nix")
			assert.is_nil(project_formatter.detect(nix_buf, "nix"))
			local sh_buf = make_buf("sh-proj/run.sh", "sh")
			assert.is_nil(project_formatter.detect(sh_buf, "sh"))
		end
	)

	it("uses .nvim-format.json over project markers", function()
		write("override-proj/.prettierrc", "{}")
		write(
			"override-proj/.nvim-format.json",
			'{"javascript": ["biome"], "python": ["black"]}'
		)

		local js_buf = make_buf("override-proj/src/main.js", "javascript")
		assert.are.same(
			{ "biome" },
			project_formatter.detect(js_buf, "javascript")
		)

		local py_buf = make_buf("override-proj/scripts/app.py", "python")
		assert.are.same({ "black" }, project_formatter.detect(py_buf, "python"))
	end)

	it("supports string override values and preserves array order", function()
		write("single-proj/.nvim-format.json", '{"nix": "alejandra"}')
		local nix_buf = make_buf("single-proj/flake.nix", "nix")
		assert.are.same(
			{ "alejandra" },
			project_formatter.detect(nix_buf, "nix")
		)

		write(
			"chain-proj/.nvim-format.json",
			'{"python": ["ruff_organize_imports", "ruff_format"]}'
		)
		local py_buf = make_buf("chain-proj/app.py", "python")
		assert.are.same(
			{ "ruff_organize_imports", "ruff_format" },
			project_formatter.detect(py_buf, "python")
		)
	end)

	it("falls through when override has no entry for the filetype", function()
		write("fallthrough-proj/.nvim-format.json", '{"python": ["black"]}')
		write("fallthrough-proj/biome.json", "{}")
		local js_buf = make_buf("fallthrough-proj/src/main.js", "javascript")
		assert.are.same(
			{ "biome" },
			project_formatter.detect(js_buf, "javascript")
		)
	end)

	it("uses the nearest override file that defines the filetype", function()
		write("mono/.nvim-format.json", '{"python": ["black"]}')
		write(
			"mono/packages/app/.nvim-format.json",
			'{"javascript": ["biome"]}'
		)
		write("mono/packages/app/pyproject.toml", "[tool.ruff]\n")

		local js_buf = make_buf("mono/packages/app/src/main.js", "javascript")
		assert.are.same(
			{ "biome" },
			project_formatter.detect(js_buf, "javascript")
		)

		local py_buf = make_buf("mono/packages/app/scripts/app.py", "python")
		assert.are.same({ "black" }, project_formatter.detect(py_buf, "python"))
	end)

	it("does not read an override at $HOME", function()
		vim.env.HOME = root .. "/home"
		write("home/.nvim-format.json", '{"lua": ["lua-format"]}')
		local buf = make_buf("home/scratch/init.lua", "lua")
		assert.is_nil(project_formatter.detect(buf, "lua"))
	end)

	it("warns once for malformed override JSON and falls through", function()
		write(
			"broken/package.json",
			'{"devDependencies": {"prettier": "^3.0.0"}}'
		)
		write("broken/.nvim-format.json", "{not json")
		local notifications = {}
		vim.notify = function(message, level)
			table.insert(notifications, { message = message, level = level })
		end

		local buf = make_buf("broken/src/main.js", "javascript")
		assert.are.same(
			{ "prettier" },
			project_formatter.detect(buf, "javascript")
		)
		assert.are.same(
			{ "prettier" },
			project_formatter.detect(buf, "javascript")
		)
		assert.are.equal(1, #notifications)
		assert.are.equal(vim.log.levels.WARN, notifications[1].level)
	end)

	it("skips a malformed override and uses an outer override", function()
		write("outer/.nvim-format.json", '{"nix": "alejandra"}')
		write("outer/pkg/.nvim-format.json", "{bad")
		vim.notify = function() end

		local buf = make_buf("outer/pkg/flake.nix", "nix")
		assert.are.same({ "alejandra" }, project_formatter.detect(buf, "nix"))
	end)

	it("warns once for invalid override values and falls through", function()
		write("invalid/.nvim-format.json", '{"javascript": []}')
		local notifications = {}
		vim.notify = function(message, level)
			table.insert(notifications, { message = message, level = level })
		end

		local buf = make_buf("invalid/src/main.js", "javascript")
		assert.is_nil(project_formatter.detect(buf, "javascript"))
		assert.is_nil(project_formatter.detect(buf, "javascript"))
		assert.are.equal(1, #notifications)
		assert.are.equal(vim.log.levels.WARN, notifications[1].level)
	end)

	it("uses the buffer name rather than the current buffer", function()
		write("other-proj/biome.json", "{}")
		local other = make_buf("other-proj/src/main.ts", "typescript")
		local current = make_buf("current/main.js", "javascript")
		local initial = vim.api.nvim_get_current_buf()
		vim.api.nvim_set_current_buf(current)

		assert.are.same(
			{ "biome" },
			project_formatter.detect(other, "typescript")
		)
		vim.api.nvim_set_current_buf(initial)
	end)

	it("returns nil for unnamed and URI buffers", function()
		local unnamed = vim.api.nvim_create_buf(false, true)
		table.insert(buffers, unnamed)
		assert.is_nil(project_formatter.detect(unnamed, "lua"))

		local uri = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_name(uri, "jdt://contents/Foo.class")
		table.insert(buffers, uri)
		assert.is_nil(project_formatter.detect(uri, "java"))
	end)
end)
