-- MIME types from the file name/extension instead of running file.exe per
-- file (spawning processes is slow on Windows). Anything not in its tables
-- still goes to file(1) through YAZI_FILE_ONE.
require("mime-ext"):setup()
require("mime-ext.local"):setup { fallback_file1 = true }

require("full-border"):setup { set = "rounded" }

require("folder-rules"):setup()
require("toggle-pane"):entry("min-parent")
require("git"):setup {
	-- Order of status signs showing in the linemode
	order = 1500,
}

-- ~/.config/yazi/init.lua

local catppuccin = require("yatline-catppuccin"):setup("mocha")

require("yatline"):setup({
	theme = catppuccin,

	-- The theme exports these as flat keys (section_separator_open, ...) but
	-- yatline only reads the nested form, so wire them across by hand.
	section_separator = { open = catppuccin.section_separator_open, close = catppuccin.section_separator_close },
	part_separator = { open = catppuccin.part_separator_open, close = catppuccin.part_separator_close },
	inverse_separator = { open = catppuccin.inverse_separator_open, close = catppuccin.inverse_separator_close },

	-- NOTE: do not set style_a/style_b/style_c here. Yatline only falls back to
	-- the theme for keys you have *not* set, and the theme's style_a is what
	-- carries bg_mode (the normal/select/unset mode colours).

	tab_width = 20,

	header_line = {
		left = {
			section_a = {
				{ type = "line", name = "tabs" },
			},
			section_c = {
				{ type = "string", name = "tab_path", params = { true, 45, 18 } },
			},
		},
		right = {
			section_c = {
				{ type = "coloreds", name = "githead" },
			},
		},
	},

	status_line = {
		left = {
			section_a = {
				{ type = "string", name = "tab_mode" },
			},
			section_b = {
				{ type = "string", name = "hovered_size" },
			},
			section_c = {
				-- trimmed, max 48, keep 20 chars each end, resolve symlinks
				{ type = "string", name = "hovered_name", params = { true, 48, 20, true } },
			},
		},
		right = {
			section_a = {
				{ type = "string", name = "cursor_position" },
			},
			section_c = {
				{ type = "coloreds", name = "count" },
				{ type = "coloreds", name = "task_states" },
			},
		},
	},
})

-- Must come after yatline:setup(). Passing the theme is what makes the git
-- colours match Catppuccin; a bare setup() falls back to hardcoded defaults.
require("yatline-githead"):setup({
	theme = catppuccin,
	show_numbers = true,
})

require("zoxide"):setup {
    update_db = true,
}
require("duckdb"):setup({
  mode = "summarized",                       -- "standard" or "summarized"
  cache_size = 500,                          -- rows cached in standard mode
  cache_enabled = true,                      -- false to skip parquet caches (sensitive data)
  auto_install_extensions = false,           -- true to download spatial/avro at preview time
  row_id = false,                            -- true, false, or "dynamic"
  minmax_column_width = 21,
  column_fit_factor = 10,
})

function Linemode:size_and_mtime()
	local mtime = math.floor(self._file.cha.mtime or 0)
	local time = ""
	if mtime > 0 then
		local fmt = os.date("%Y", mtime) == os.date("%Y") and "%b %d %H:%M" or "%b %d  %Y"
		time = tostring(os.date(fmt, mtime))
	end

	local size = self._file:size()
	return string.format("%s %s", size and ya.readable_size(size) or "-", time)
end
