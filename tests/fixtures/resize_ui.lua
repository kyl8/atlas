local spinner = atlas.ui.spinner("A long status message that follows the resized terminal")
local sizes = {}
for _ = 1, 18 do
    local caps = atlas.ui.capabilities()
    sizes[caps.width .. "x" .. caps.height] = true
    atlas.sleep(130)
end
spinner:finish()

local progress = atlas.ui.progress("Download progress")
progress:update({current=42, total=100, speed=10, eta=6, estimated=true, label="Download progress"})
progress:finish()

assert(atlas.ui.format_size(1048576) == "1.0 MB")
assert(atlas.ui.format_duration(3200) == "3.2 s")
assert(atlas.ui.monotonic_ms() > 0)
atlas.ui.list({{"Output", "Audio"}, {"Folder", {value="D:/Music", style="path"}}})

for size in pairs(sizes) do atlas.ui.data("SIZE=" .. size .. "\n") end
atlas.ui.data("RESIZE_OK\n")
