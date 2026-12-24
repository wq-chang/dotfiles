local M = {}

---@param src string
---@param pattern string
---@return boolean
local function contains_string(src, pattern)
	if string.find(src, pattern) then
		return true
	end
	return false
end

--- Walk upward from the current buffer's directory looking for any of the
--- given markers; the first marker found (in argument order) wins. Returns ""
--- when nothing is found, when the buffer is a `jdt://` virtual buffer, or
--- when the walk reaches `$HOME`.
---@param markers string[]
---@return string
function M.find_marker_in_parent(markers)
	local excluded_patterns = { "jdt://" }
	local current_file = vim.fn.expand("%:p")
	for _, excluded_pattern in ipairs(excluded_patterns) do
		if contains_string(current_file, excluded_pattern) then
			return ""
		end
	end

	local home_dir = os.getenv("HOME")
	for _, marker in ipairs(markers) do
		local current_dir = vim.fn.fnamemodify(current_file, ":h")

		while
			current_dir ~= home_dir
			and current_dir ~= "/"
			and current_dir ~= ""
			and current_dir ~= "."
		do
			local marker_file = current_dir .. "/" .. marker
			if vim.loop.fs_stat(marker_file) then
				return current_dir
			end

			current_dir = vim.fn.fnamemodify(current_dir, ":h")
		end
	end

	return ""
end

--- Walk upward from an explicit directory looking for any of the given markers.
--- Returns the nearest ancestor directory containing at least one marker, or
--- nil when none is found before `$HOME` or the filesystem root.
---@param start_dir string
---@param markers string[]
---@return string|nil
function M.find_nearest_dir(start_dir, markers)
	if start_dir == nil or start_dir == "" then
		return nil
	end

	local home_dir = os.getenv("HOME")
	local current_dir = vim.fs.normalize(start_dir)

	while
		current_dir ~= home_dir
		and current_dir ~= "/"
		and current_dir ~= ""
		and current_dir ~= "."
	do
		for _, marker in ipairs(markers) do
			if vim.loop.fs_stat(current_dir .. "/" .. marker) then
				return current_dir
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

return M
