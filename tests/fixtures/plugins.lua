-- Offline executables. Any unexpected call fails the command.
local root = atlas.getenv("USERPROFILE") .. "/.atlas/tools/"
atlas.tools = {}
for _, name in ipairs({"agy", "yt-dlp", "ffmpeg", "ffprobe", "kew", "fzf"}) do
    atlas.tools[name] = root .. name .. ".exe"
end
atlas.download = {js_runtime=false}
local sep = string.char(31)
atlas.exec = function(exe, args, opts)
    local function after(flag)
        for i, arg in ipairs(args) do
            if arg == flag then return args[i + 1] end
        end
    end
    local result = {exit_code=0, stdout="", stderr=""}
    if exe:match("agy%.exe$") then
        assert(#args == 1 and args[1] == "--version")
        result.exit_code = 17
    elseif exe:match("yt%-dlp%.exe$") then
        assert(args[1] == "--ignore-config")
        if args[#args]:match("^ytsearch") then
            assert(args[#args] == "ytsearch6:two words")
            for index = 1, 4 do
                result.stdout = result.stdout .. "ATLAS_SEARCH:" .. table.concat({
                    "id", "Item " .. index, "1:00", "channel", "https://youtu.be/example", "NA"
                }, sep) .. "\n"
            end
        elseif after("--playlist-items") then
            assert(after("--playlist-items") == "1,3")
            assert(after("--audio-format") == "vorbis")
            opts.on_stdout("ATLAS_TITLE:Example\nATLAS_FI")
            opts.on_stdout("LE:sample.ogg\r\n")
        elseif after("-f") then
            for part in after("-f"):gmatch("[^/]+") do assert(part:find("[height<=720]", 1, true)) end
            opts.on_stdout("ATLAS_FILE:sample.mp4")
        else
            error("unexpected yt-dlp arguments")
        end
    else
        error("unexpected external process " .. exe)
    end
    return result
end
