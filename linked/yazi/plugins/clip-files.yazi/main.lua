--- @since 26.9.1
-- Put the selected files (or the hovered one) on the Windows clipboard as
-- files, so they paste in Explorer and other apps. Uses Windows PowerShell
-- 5.1's Set-Clipboard -LiteralPath: pwsh 7 dropped file support, and this
-- way no extra clipboard tool is needed. Windows only.

local selected_or_hovered = ya.sync(function()
	local tab, paths = cx.active, {}
	for _, u in pairs(tab.selected) do
		paths[#paths + 1] = tostring(u.path)
	end
	if #paths == 0 and tab.current.hovered then
		paths[1] = tostring(tab.current.hovered.url.path)
	end
	return paths
end)

local function notify(content, level)
	ya.notify { title = "Clipboard", content = content, level = level, timeout = 5 }
end

return {
	entry = function()
		if ya.target_family() ~= "windows" then
			return notify("clip-files only works on Windows", "warn")
		end

		ya.emit("escape", { visual = true })
		local paths = selected_or_hovered()
		if #paths == 0 then
			return notify("No file selected", "warn")
		end

		-- Paths go through an environment variable, one per line, so spaces,
		-- quotes and $ in names never pass through a command line.
		local output, err = Command("powershell.exe")
			:arg({
				"-NoProfile",
				"-NonInteractive",
				"-Command",
				"Set-Clipboard -LiteralPath ($env:YAZI_CLIP_FILES -split \"`n\")",
			})
			:env("YAZI_CLIP_FILES", table.concat(paths, "\n"))
			:stdout(Command.PIPED)
			:stderr(Command.PIPED)
			:output()

		if output and output.status.success then
			notify(string.format("Copied %d file%s", #paths, #paths == 1 and "" or "s"), "info")
		else
			notify("Copy failed: " .. (output and output.stderr or tostring(err)), "error")
		end
	end,
}
