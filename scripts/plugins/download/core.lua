local M = {}

local ui = atlas.ui
local fs = atlas.fs
local field_separator = string.char(31)
local preview_cache_directory
local presentation

local function join(left, right)
    return left:gsub("[\\/]+$", "") .. "/" .. right
end

local function trim(value)
    return (value or ""):match("^%s*(.-)%s*$")
end

local function first_line(value)
    return (value or ""):match("[^\r\n]+") or ""
end

local json_string = atlas.json_string

local function exists(path)
    return path ~= nil and path ~= "" and fs.exists(path) == true and fs.is_dir(path) == false
end

local function execute(executable, arguments, options)
    local result, reason = atlas.exec(executable, arguments, options)
    if not result then return nil, reason end
    return result
end

local function add(arguments, ...)
    for index = 1, select("#", ...) do arguments[#arguments + 1] = select(index, ...) end
end

local function tools()
    local custom = atlas.download or {}
    local problems = {}
    local function resolve(name, explicit)
        local path, reason
        if explicit then path, reason = fs.resolve(explicit)
        else path, reason = atlas.which(name) end
        if path and exists(path) then return path end
        problems[name] = reason or (name .. " was not found. Check PATH or ~/.atlas/tools.")
    end
    local yt_dlp = resolve("yt-dlp", custom.yt_dlp)
    local ffmpeg = resolve("ffmpeg", custom.ffmpeg)
    local ffprobe = resolve("ffprobe", custom.ffprobe)
    local runtime = custom.js_runtime
    if runtime == nil then
        local node = atlas.which("node")
        runtime = node and ("node:" .. node) or nil
    elseif runtime == false then runtime = nil end
    local system_root = atlas.getenv("SystemRoot") or "C:/Windows"
    local curl = custom.curl or (atlas.tools or {}).curl or join(system_root, "System32/curl.exe")
    return {
        problems=problems, yt_dlp=yt_dlp,
        ffmpeg=ffmpeg,
        ffprobe=ffprobe,
        ffmpeg_dir=ffmpeg and ffmpeg:gsub("[\\/][^\\/]+$", "") or nil,
        js_runtime=runtime,
        curl=curl
    }
end

local function copy(source)
    local result = {}
    for key, value in pairs(source) do result[key] = value end
    return result
end

local function parse(arguments, settings)
    local options = copy(settings)
    options.format = settings.audio_format
    options.audio_bitrate = settings.audio_bitrate
    options.quality = settings.video_quality
    options.codec = settings.video_codec
    options.container = settings.video_container
    options.search_provider = settings.search_provider
    options.search_limit = settings.search_limit
    options.search_page = 1
    options.audio = settings.mode == "audio"
    options.output = settings.output
    options.playlist_mode = settings.playlist
    options.media_explicit = false
    local positional = {}
    local values = {
        ["--download"]="url", ["--output"]="output", ["--format"]="format",
        ["--quality"]="quality", ["--codec"]="codec", ["--container"]="container",
        ["--filename"]="filename", ["--items"]="playlist_items",
        ["--browser"]="browser", ["--subtitles"]="subtitles",
        ["--bitrate"]="audio_bitrate", ["--mode"]="mode",
        ["--search"]="search_query", ["--provider"]="search_provider",
        ["--limit"]="search_limit", ["--page"]="search_page"
    }
    local index = 1
    while index <= #arguments do
        local value = arguments[index]
        local key = values[value]
        if key then
            if index == #arguments then return nil, value .. " requires a value" end
            options[key] = arguments[index + 1]
            if key == "format" or key == "audio_bitrate" then options.mode = "audio" end
            if key == "format" or key == "audio_bitrate" or key == "mode"
                or key == "quality" or key == "codec" or key == "container" then
                options.media_explicit = true
            end
            index = index + 2
        elseif value == "--audio" then
            options.audio = true; options.mode = "audio"; options.media_explicit = true; index = index + 1
        elseif value == "--here" then options.output = "current"; index = index + 1
        elseif value == "--playlist" or value == "--all" then options.playlist_mode = "all"; options.is_playlist = true; index = index + 1
        elseif value == "--select" then options.playlist_mode = "select"; options.is_playlist = true; index = index + 1
        elseif value == "--single" then options.playlist_mode = "single"; index = index + 1
        elseif value == "--no-metadata" then options.metadata = false; index = index + 1
        elseif value == "--no-thumbnail" then options.thumbnail = false; index = index + 1
        elseif value:sub(1, 1) == "-" then return nil, "unknown option " .. value
        else positional[#positional + 1] = value; index = index + 1 end
    end
    if options.quality == "best" or options.quality == "max" then options.quality = "highest" end
    if options.quality:match("^%d+$") then options.quality = options.quality .. "p" end
    options.audio_bitrate = options.audio_bitrate:upper()
    if options.audio_bitrate:match("^%d+$") and options.audio_bitrate ~= "0" then
        options.audio_bitrate = options.audio_bitrate .. "K"
    end
    options.search_limit = tonumber(options.search_limit)
    options.search_page = tonumber(options.search_page)
    if options.mode == "audio" then options.audio = true
    elseif options.mode == "video" then options.audio = false
    else return nil, "invalid mode '" .. tostring(options.mode) .. "'" end
    options.is_playlist = options.playlist_items ~= nil or options.playlist_mode == "all" or options.playlist_mode == "select"
    return options, positional
end

local choices = {
    quality = { highest=true, ["2160p"]=true, ["1440p"]=true, ["1080p"]=true,
        ["720p"]=true, ["480p"]=true, ["360p"]=true, ["240p"]=true, ["144p"]=true },
    codec = { auto=true, h264=true, av1=true, vp9=true },
    container = { mp4=true, mkv=true, webm=true },
    format = { best=true, mp3=true, m4a=true, opus=true, ogg=true, wav=true, flac=true },
    filename = { classic=true, basic=true, pretty=true, nerdy=true },
    audio_bitrate = { ["0"]=true, ["128K"]=true, ["192K"]=true, ["256K"]=true, ["320K"]=true },
    search_provider = { youtube=true, soundcloud=true, all=true }
}

local function validate(options)
    for key, values in pairs(choices) do
        if not values[options[key]] then return nil, "invalid " .. key .. " '" .. tostring(options[key]) .. "'" end
    end
    if options.playlist_items and (not options.playlist_items:find("%d") or options.playlist_items:find("[^%d,:%-]")) then
        return nil, "playlist items must use indices or ranges such as 1,3,5-8"
    end
    if not options.search_limit or options.search_limit % 1 ~= 0
        or options.search_limit < 1 or options.search_limit > 50 then
        return nil, "search limit must be an integer from 1 to 50"
    end
    if not options.search_page or options.search_page % 1 ~= 0 or options.search_page < 1
        or options.search_page > math.ceil(50 / options.search_limit) then
        return nil, "search page must start within the first 50 results"
    end
    return true
end

local function find_provider(providers, url)
    for _, provider in ipairs(providers) do
        if provider.matches(url) then return provider end
    end
    return nil
end

local function output_directory(value)
    local path, reason
    if value == nil or value == "music" then
        local profile = atlas.getenv("USERPROFILE")
        if not profile then return nil, "USERPROFILE is not available" end
        path, reason = fs.resolve(join(profile, "Music"))
    elseif value == "current" then
        path, reason = fs.cwd()
    else
        path, reason = fs.resolve(value)
    end
    if not path then return nil, reason end
    if not fs.exists(path) then
        local created, create_reason = fs.mkdir(path)
        if not created then return nil, create_reason end
    end
    local directory, directory_reason = fs.is_dir(path)
    if not directory then return nil, directory_reason or "output path is not a directory" end
    return path
end

local function split_fields(value)
    local fields = {}
    for field in (value .. field_separator):gmatch("(.-)" .. field_separator) do
        fields[#fields + 1] = trim(field)
    end
    return fields
end

local function number(value)
    local parsed = tonumber(value)
    if not parsed or parsed < 0 then return nil end
    return parsed
end

local function line_stream(on_line)
    local buffer = ""
    local function consume(chunk)
        buffer = buffer .. chunk
        while true do
            local ending = buffer:find("\n", 1, true)
            if not ending then break end
            local line = buffer:sub(1, ending - 1):gsub("\r$", "")
            buffer = buffer:sub(ending + 1)
            on_line(line)
        end
    end
    local function finish()
        if buffer ~= "" then on_line(buffer:gsub("\r$", "")); buffer = "" end
    end
    return consume, finish
end

local function format_bytes(value)
    return ui.format_size(math.floor(value))
end

local function useful_error(result)
    local text = trim((result.stderr or "") .. "\n" .. (result.stdout or ""))
    local selected
    for line in text:gmatch("[^\r\n]+") do
        if line:match("^ERROR:") then selected = line:gsub("^ERROR:%s*", "") end
    end
    return selected or (first_line(text) ~= "" and first_line(text) or "yt-dlp failed")
end

local function ensure_tools(resolved)
    if not resolved.yt_dlp then return nil, resolved.problems["yt-dlp"] end
    if not resolved.ffmpeg then return nil, resolved.problems.ffmpeg end
    if not resolved.ffprobe then return nil, resolved.problems.ffprobe end
    return true
end

local function discovery_arguments(provider, url, options, resolved)
    local arguments = {
        "--ignore-config", "--flat-playlist", "--yes-playlist", "--encoding", "utf-8", "--no-colors", "--no-warnings",
        "--print", "playlist:ATLAS_PLAYLIST:%(playlist)s" .. field_separator .. "%(playlist_count)s",
        "--print", "ATLAS_ENTRY:%(playlist_index)s" .. field_separator .. "%(id)s"
            .. field_separator .. "%(title)s" .. field_separator .. "%(uploader)s"
            .. field_separator .. "%(duration_string)s" .. field_separator .. "%(webpage_url)s"
    }
    if options.browser and options.browser ~= "" then add(arguments, "--cookies-from-browser", options.browser) end
    for _, value in ipairs(provider.discovery_arguments(resolved)) do arguments[#arguments + 1] = value end
    add(arguments, "--", url)
    return arguments
end

local function inspect_playlist(provider, url, options, resolved)
    local result, reason = execute(resolved.yt_dlp, discovery_arguments(provider, url, options, resolved), {
        spinner="Reading playlist"
    })
    if not result then return nil, nil, reason end
    if result.exit_code ~= 0 then return nil, nil, useful_error(result) end
    local entries = {}
    local playlist = { title="", count=0 }
    for line in ((result.stdout or "") .. "\n" .. (result.stderr or "")):gmatch("[^\r\n]+") do
        local list = line:match("^ATLAS_PLAYLIST:(.*)$")
        if list then
            local fields = split_fields(list)
            playlist.title = fields[1] ~= "NA" and fields[1] or ""
            playlist.count = number(fields[2]) or playlist.count
        end
        local entry = line:match("^ATLAS_ENTRY:(.*)$")
        if entry then
            local fields = split_fields(entry)
            entries[#entries + 1] = {
                index=number(fields[1]) or #entries + 1,
                id=fields[2] or "", title=fields[3] or "Untitled",
                author=fields[4] ~= "NA" and fields[4] or "",
                duration=fields[5] ~= "NA" and fields[5] or "",
                url=fields[6] ~= "NA" and fields[6] or ""
            }
        end
    end
    if playlist.count == 0 then playlist.count = #entries end
    return entries, playlist
end

local function select_playlist(entries, playlist)
    local items = {}
    for _, entry in ipairs(entries) do
        local description = entry.author
        if entry.duration ~= "" then
            description = description ~= "" and description .. "  -  " .. entry.duration or entry.duration
        end
        items[#items + 1] = {
            value=tostring(entry.index),
            label=string.format("%02d  %s", entry.index, entry.title),
            description=description
        }
    end
    local selected, reason = presentation.pick(items, "Playlist tracks",
        (playlist.title ~= "" and playlist.title .. " · " or "") .. #entries .. " tracks", true)
    if not selected then return nil, reason end
    return selected
end

local function prepare_playlist(provider, url, options, resolved)
    if options.playlist_items then return true end
    local inspect = options.playlist_mode == "select"
        or (options.playlist_mode == "ask" and provider.likely_playlist(url))
    if not inspect then return true end
    local entries, playlist, reason = inspect_playlist(provider, url, options, resolved)
    if not entries then return nil, reason end
    if #entries == 0 then return nil, "playlist has no available entries" end
    if #entries == 1 then
        options.playlist_mode = "single"
        options.is_playlist = false
        return true
    end
    if not ui.interactive() then
        return nil, "choose --single, --all or --items for a non-interactive playlist"
    end
    options.is_playlist = true
    local selected, select_reason = select_playlist(entries, playlist)
    if not selected then return nil, select_reason end
    if #selected == 0 then return false end
    options.playlist_items = table.concat(selected, ",")
    return true
end

local function common_arguments(provider, url, options, resolved)
    local filename = provider.filename(url, options)
    if options.is_playlist then
        filename = "[%(playlist_id)s]/%(playlist_index)03d - " .. filename
    end
    local arguments = {
        "--ignore-config", "--no-simulate", "--newline", "--encoding", "utf-8", "--no-colors", "--progress", "--progress-delta", "0.1",
        "--windows-filenames", "--trim-filenames", "240",
        "--ffmpeg-location", resolved.ffmpeg_dir,
        "--output", join(options.output, filename),
        "--progress-template", "download:ATLAS_PROGRESS:%(info.playlist_index)s" .. field_separator
            .. "%(info.playlist_count)s" .. field_separator .. "%(progress.downloaded_bytes)s"
            .. field_separator .. "%(progress.total_bytes)s"
            .. field_separator .. "%(progress.speed)s" .. field_separator .. "%(progress.eta)s"
            .. field_separator .. "%(info.format_id)s" .. field_separator .. "%(progress.status)s"
            .. field_separator .. "%(progress.total_bytes_estimate)s"
            .. field_separator .. "%(info.vcodec)s" .. field_separator .. "%(info.acodec)s",
        "--progress-template", "postprocess:ATLAS_STAGE:%(progress.status)s" .. field_separator
            .. "%(progress.postprocessor)s",
        "--print", "before_dl:ATLAS_ITEM:%(playlist_index)s" .. field_separator
            .. "%(playlist_count)s" .. field_separator .. "%(title)s",
        "--print", "before_dl:ATLAS_TITLE:%(title)s",
        "--print", "before_dl:ATLAS_AUTHOR:%(uploader)s",
        "--print", "after_move:ATLAS_FILE:%(filepath)s"
    }
    if options.playlist_items then add(arguments, "--yes-playlist", "--playlist-items", options.playlist_items)
    elseif options.playlist_mode == "all" then add(arguments, "--yes-playlist")
    else add(arguments, "--no-playlist") end
    if options.browser and options.browser ~= "" then add(arguments, "--cookies-from-browser", options.browser) end
    if options.subtitles and options.subtitles ~= "" then add(arguments, "--write-subs", "--sub-langs", options.subtitles, "--embed-subs") end
    if options.metadata then
        add(arguments, "--embed-metadata", "--embed-chapters",
            "--parse-metadata", "%(uploader|)s:%(meta_artist)s",
            "--parse-metadata", "%(playlist_title|)s:%(meta_album)s",
            "--parse-metadata", "%(playlist_index|)s:%(meta_track)s")
    end
    if options.thumbnail then
        local can_embed = (options.audio and options.format ~= "wav")
            or (not options.audio and options.container ~= "webm")
        add(arguments, "--convert-thumbnails", "jpg",
            can_embed and "--embed-thumbnail" or "--write-thumbnail")
    end
    if options.format == "ogg" then
        options = copy(options)
        options.format = "vorbis"
    end
    for _, value in ipairs(provider.arguments(url, options, resolved)) do arguments[#arguments + 1] = value end
    add(arguments, "--", url)
    return arguments
end

local function actual_size(file, resolved)
    if not file or file == "" or not exists(file) then return nil end
    local result = execute(resolved.ffprobe, {
        "-v", "error", "-show_entries", "format=size",
        "-of", "default=noprint_wrappers=1:nokey=1", "--", file
    })
    if not result or result.exit_code ~= 0 then return nil end
    return number(trim(result.stdout))
end

local function run_download(providers, url, options)
    local provider = find_provider(providers, url)
    if not provider then return nil, "supported URLs are YouTube and SoundCloud" end
    if provider.audio_only(url, options) then options.audio = true; options.mode = "audio" end
    local resolved = tools()
    local ready, tool_error = ensure_tools(resolved)
    if not ready then return nil, tool_error end
    local destination, destination_error = output_directory(options.output)
    if not destination then return nil, destination_error end
    options.output = destination
    local prepared, playlist_error = prepare_playlist(provider, url, options, resolved)
    if prepared == false then ui.muted("Selection cancelled"); return true end
    if not prepared then return nil, playlist_error end

    presentation.start(provider.name, options, destination)
    local started = ui.monotonic_ms()
    local transfer = presentation.transfer()
    local streamed = { files={} }
    local current_item, previous_downloaded
    local on_line = function(line)
        if line:find("has already been downloaded", 1, true) then streamed.already_downloaded = true end
        local item = line:match("^ATLAS_ITEM:(.*)$")
        if item then
            local fields = split_fields(item)
            local index = number(fields[1])
            local total = number(fields[2])
            current_item = fields[1] .. ":" .. (fields[3] or "")
            previous_downloaded=nil
            transfer.item(fields[3] or "", index, total)
            if not streamed.title then streamed.title = fields[3] end
            return
        end
        local file = line:match("^ATLAS_FILE:(.*)$")
        if file then
            streamed.files[#streamed.files + 1] = trim(file)
            transfer.activity("Finalizing saved file")
            return
        end
        local title = line:match("^ATLAS_TITLE:(.*)$")
        if title and not streamed.title then streamed.title = trim(title); return end
        local author = line:match("^ATLAS_AUTHOR:(.*)$")
        if author and not streamed.author then streamed.author = trim(author); return end
        local stage = line:match("^ATLAS_STAGE:(.*)$")
        if stage then
            local fields = split_fields(stage)
            local labels = {
                ExtractAudio="Converting audio", Merger="Merging audio and video",
                EmbedThumbnail="Embedding cover", Metadata="Writing metadata",
                VideoConvertor="Converting video", VideoRemuxer="Saving video container",
                MoveFiles="Saving file", FFmpegMetadata="Writing metadata"
            }
            transfer.activity(labels[fields[2]] or "Processing media")
            return
        end
        local progress = line:match("^ATLAS_PROGRESS:(.*)$")
        if not progress then return end
        local fields = split_fields(progress)
        local downloaded = number(fields[3])
        local total = number(fields[4])
        local speed = number(fields[5])
        local estimate = number(fields[9])
        local stream = (current_item or "single") .. ":" .. (fields[7] or "")
        if fields[8] == "finished" then
            transfer.activity("Preparing next stage")
            previous_downloaded=nil
            return
        end
        if previous_downloaded and downloaded and downloaded < previous_downloaded then transfer.stop() end
        previous_downloaded=downloaded
        local label = options.audio and "Audio" or "Media"
        if fields[10] and fields[10] ~= "NA" and fields[10] ~= "none" then label="Video"
        elseif fields[11] and fields[11] ~= "NA" and fields[11] ~= "none" then label="Audio" end
        local snapshot = {
            current=math.floor(downloaded or 0), total=math.floor(total or estimate or 0),
            estimated=not total and estimate ~= nil, speed=speed or 0, eta=number(fields[6]),
            label=label
        }
        transfer.progress(snapshot, stream)
    end
    local on_stdout, finish_stream = line_stream(on_line)
    local on_stderr, finish_errors = line_stream(on_line)
    local result, execute_error = execute(resolved.yt_dlp, common_arguments(provider, url, options, resolved), {
        spinner=false, collect_stdout=false, on_stdout=on_stdout, on_stderr=on_stderr
    })
    finish_stream()
    finish_errors()
    transfer.stop()
    local elapsed = ui.monotonic_ms() - started
    if not result then return nil, execute_error end
    if result.exit_code ~= 0 then
        if #streamed.files > 0 and ui.human() then
            ui.warning(#streamed.files .. " files saved before the interruption")
            presentation.list({ { "Folder", { value=destination, style="path" } } })
        end
        return nil, useful_error(result)
    end

    local count = #streamed.files
    local file = count == 1 and streamed.files[1] or nil
    if count == 0 and not streamed.already_downloaded then
        return nil, "yt-dlp finished without reporting a saved file"
    end
    local file_size = ui.human() and file and actual_size(file, resolved) or nil
    if ui.json() then
        local files = {}
        for _, path in ipairs(streamed.files) do files[#files + 1] = json_string(path) end
        ui.data("{" .. '"provider":' .. json_string(provider.id)
            .. ',"title":' .. json_string(streamed.title or "")
            .. ',"author":' .. json_string(streamed.author or "")
            .. ',"files":[' .. table.concat(files, ",") .. "]}\n")
    else
        presentation.finish(provider.name, options, streamed, destination, file_size, elapsed)
    end
    return true
end

local function configured_media(options)
    return presentation.media(options)
end

local function choose_media(options, count)
    if options.media_explicit or not ui.interactive() then return true end
    local destination = output_directory(options.output) or options.output
    local selected, reason = presentation.pick({
        { value="default", label="Saved preset", description=configured_media(options) },
        { value="audio-mp3", label="MP3 audio", description="320 kbps · compatible with most players" },
        { value="video-max", label="MP4 video", description="Highest available quality" },
        { value="audio-m4a", label="M4A audio", description="Best available · AAC container" },
        { value="audio-opus", label="Opus audio", description="Best available · efficient audio" },
        { value="video-1080", label="MP4 · 1080p", description="Up to 1080p · smaller video" }
    }, "Download format", (count or 1) .. " selected · " .. destination)
    if not selected then return nil, reason end
    local preset = selected[1]
    if not preset then return false end
    if preset == "audio-mp3" then
        options.mode="audio"; options.audio=true; options.format="mp3"; options.audio_bitrate="320K"
    elseif preset == "audio-m4a" then
        options.mode="audio"; options.audio=true; options.format="m4a"; options.audio_bitrate="0"
    elseif preset == "audio-opus" then
        options.mode="audio"; options.audio=true; options.format="opus"; options.audio_bitrate="0"
    elseif preset == "video-max" then
        options.mode="video"; options.audio=false; options.quality="highest"; options.container="mp4"
    elseif preset == "video-1080" then
        options.mode="video"; options.audio=false; options.quality="1080p"; options.container="mp4"
    end
    return true
end

local function search_provider(provider, query, options, resolved, limit)
    local marker = "ATLAS_SEARCH:%(id)s" .. field_separator .. "%(title)s"
        .. field_separator .. "%(duration_string)s"
        .. field_separator .. "%(channel_id)s"
        .. field_separator .. "%(webpage_url)s"
        .. field_separator .. "%(thumbnail)s"
    local arguments = {
        "--ignore-config", "--encoding", "utf-8", "--no-colors", "--no-warnings", "--ignore-errors", "--skip-download",
        "--playlist-end", tostring(limit), "--print", marker
    }
    if provider.search_flat then arguments[#arguments + 1] = "--flat-playlist" end
    if options.browser and options.browser ~= "" then add(arguments, "--cookies-from-browser", options.browser) end
    if not provider.search_flat then
        for _, value in ipairs(provider.discovery_arguments(resolved)) do arguments[#arguments + 1] = value end
    end
    add(arguments, "--", provider.search_query(query, limit))
    local result, reason = execute(resolved.yt_dlp, arguments, {
        spinner="Searching " .. provider.name
    })
    if not result then return nil, reason end
    local found_items = {}
    for line in (result.stdout or ""):gmatch("[^\r\n]+") do
        local value = line:match("^ATLAS_SEARCH:(.*)$")
        if value then
            local fields = split_fields(value)
            local item = {
                provider=provider,
                id=fields[1] or "",
                title=fields[2] ~= "NA" and fields[2] or "Untitled",
                duration=fields[3] ~= "NA" and fields[3] or "?",
                channel_id=fields[4] ~= "NA" and fields[4] or "",
                url=fields[5] ~= "NA" and fields[5] or "",
                thumbnail=fields[6] ~= "NA" and fields[6] or "",
                search_rank=#found_items + 1
            }
            if provider.matches(item.url) and (not provider.accept_search_item or provider.accept_search_item(item)) then
                found_items[#found_items + 1] = item
            end
        end
    end
    if #found_items == 0 and result.exit_code ~= 0 then return nil, useful_error(result) end
    return found_items
end

local function fetch_search_results(selected_providers, query, options, resolved)
    local results = {}
    local errors = {}
    local provider_count = #selected_providers
    local scan_limit = math.min(50, options.search_limit * math.max(3, options.search_page))
    local base = math.floor(scan_limit / provider_count)
    local remainder = scan_limit % provider_count
    for index, provider in ipairs(selected_providers) do
        local provider_limit = base + (index <= remainder and 1 or 0)
        if provider_limit > 0 then
            local found, reason = search_provider(provider, query, options, resolved, provider_limit)
            if found then
                for _, item in ipairs(found) do results[#results + 1] = item end
            elseif reason then errors[#errors + 1] = provider.name .. ": " .. reason end
        end
    end
    if #results == 0 then
        return nil, #errors > 0 and table.concat(errors, "; ") or "no results found"
    end
    return results
end

local function search_label(item)
    if item.duration == "?" then return item.title end
    return item.title .. "  ·  " .. item.duration
end

local function emit_search_page(results)
    for _, item in ipairs(results) do ui.data(search_label(item) .. "\n") end
end

local function cache_text(value)
    local cleaned = tostring(value or ""):gsub("[\r\n" .. field_separator .. "]", " ")
    return cleaned
end

local function cached_search(providers, query, options, resolved)
    local ids = {}
    local by_id = {}
    for _, provider in ipairs(providers) do
        ids[#ids + 1] = provider.id
        by_id[provider.id] = provider
    end
    local key = table.concat({ cache_text(query), table.concat(ids, ","),
        tostring(options.search_limit), tostring(math.max(3, options.search_page)), cache_text(options.browser), cache_text(resolved.yt_dlp) }, field_separator)
    local path = preview_cache_directory and join(preview_cache_directory, "search-cache.tsv")
    local source = path and exists(path) and fs.read(path)
    local now = os.time()
    if source and #source <= 1048576 then
        local header, saved_key, body = source:match("^([^\n]+)\n([^\n]+)\n(.*)$")
        local stamp = header and tonumber(header:match("^DLSEARCH2:(%d+)$"))
        if saved_key == key and stamp and now >= stamp and now - stamp <= 45 then
            local results = {}
            for line in body:gmatch("[^\r\n]+") do
                local fields = split_fields(line)
                if not by_id[fields[1]] or #fields < 7 or #results >= 50 then
                    results = {}
                    break
                end
                results[#results + 1] = {
                    provider=by_id[fields[1]], id=fields[2], title=fields[3], duration=fields[4],
                    channel_id=fields[5], url=fields[6], thumbnail=fields[7], search_rank=#results + 1
                }
            end
            if #results > 0 then return results end
        end
    end
    local results, reason = fetch_search_results(providers, query, options, resolved)
    if not results then return nil, reason end
    if path and fs.mkdir(preview_cache_directory) then
        local lines = { "DLSEARCH2:" .. now, key }
        for _, item in ipairs(results) do
            lines[#lines + 1] = table.concat({ cache_text(item.provider.id), cache_text(item.id),
                cache_text(item.title), cache_text(item.duration), cache_text(item.channel_id),
                cache_text(item.url), cache_text(item.thumbnail) }, field_separator)
        end
        fs.write_atomic(path, table.concat(lines, "\n") .. "\n", source or "")
    end
    return results
end

local function write_preview_cache(results)
    if not preview_cache_directory then return nil end
    local created = fs.mkdir(preview_cache_directory)
    if not created then return nil end
    local lines = {}
    for _, item in ipairs(results) do
        local thumbnail = item.provider.preview_url and item.provider.preview_url(item)
            or item.thumbnail or ""
        lines[#lines + 1] = table.concat({
            cache_text(item.provider.id), cache_text(item.id), cache_text(item.title),
            cache_text(item.duration), cache_text(thumbnail),
            cache_text(item.provider.preview_fallback_url and item.provider.preview_fallback_url(item))
        }, field_separator)
    end
    local path = join(preview_cache_directory, "search-preview.tsv")
    local previous = exists(path) and fs.read(path) or ""
    local saved = previous and fs.write_atomic(path, table.concat(lines, "\n") .. "\n", previous)
    return saved and path or nil
end

local function read_preview_entry(path, requested_index)
    if path ~= join(preview_cache_directory, "search-preview.tsv") then return nil end
    local source = fs.read(path)
    if not source then return nil end
    local index = tonumber(requested_index)
    if not index then return nil end
    local current = 0
    for line in source:gmatch("[^\r\n]+") do
        if current == index then
            local fields = split_fields(line)
            return {
                provider=fields[1] or "media", id=fields[2] or "item",
                title=fields[3] or "Untitled", duration=fields[4] or "?",
                thumbnail=fields[5] or "", fallback=fields[6] or ""
            }
        end
        current = current + 1
    end
    return nil
end

local function preview_search(path, requested_index, backend, cell_width, cell_height)
    atlas.sleep(400)
    local item = read_preview_entry(path, requested_index)
    if not item then return true end
    if item.thumbnail ~= "" then
        local covers = join(preview_cache_directory, "covers")
        fs.mkdir(covers)
        local safe_id = (item.provider .. "-" .. item.id):gsub("[^%w_.-]", "_")
        local quality = item.thumbnail:find("maxresdefault", 1, true) and "-maxres" or "-hd"
        local image = join(covers, safe_id .. quality .. ".jpg")
        if not exists(image) then
            local resolved = tools()
            local saved
            for _, url in ipairs({ item.thumbnail, item.fallback }) do
                if url:match("^https://") then
                    local result = execute(resolved.curl, {
                        "--disable", "--fail", "--silent", "--location", "--proto", "=https", "--max-time", "6",
                        "--max-filesize", "4194304", "--", url
                    }, { spinner=false })
                    if result and result.exit_code == 0 and #result.stdout > 0
                        and #result.stdout <= 4194304 then
                        saved = fs.write_atomic(image, result.stdout, "")
                        if saved then break end
                    end
                end
            end
            if not saved and not exists(image) then image = nil end
        end
        if image then
            local columns = tonumber(atlas.getenv("FZF_PREVIEW_COLUMNS")) or 34
            local lines = tonumber(atlas.getenv("FZF_PREVIEW_LINES")) or 13
            local rendered = ui.image(image, {
                max_width=math.max(1, math.min(64, columns - 2)),
                max_height=math.max(1, math.min(24, lines - 1)),
                backend=backend == "sixel" and "sixel" or "blocks",
                cell_width=tonumber(cell_width),
                cell_height=tonumber(cell_height),
                pixel_scale=1.25,
                viewport_width=columns,
                center=true
            })
            if rendered and rendered.native then return true end
        end
    end
    ui.highlight(item.title)
    return true
end

local function command_quote(value)
    return '"' .. tostring(value):gsub('"', '""') .. '"'
end

local function search_media(providers, query, options)
    query = trim(query)
    if query == "" then return nil, "search query cannot be empty" end
    local resolved = tools()
    if not resolved.yt_dlp then return nil, resolved.problems["yt-dlp"] end
    local selected_providers = {}
    for _, provider in ipairs(providers) do
        if options.search_provider == "all" or options.search_provider == provider.id then
            selected_providers[#selected_providers + 1] = provider
        end
    end
    if #selected_providers == 0 then return nil, "no provider matches " .. options.search_provider end

    local page = options.search_page
    local all_results, search_error = cached_search(selected_providers, query, options, resolved)
    if not all_results then return nil, search_error end
    local function current_page()
        local first = (page - 1) * options.search_limit + 1
        if first > #all_results then return nil, "no results on page " .. page end
        local last = math.min(first + options.search_limit - 1, #all_results)
        local results = {}
        for index = first, last do results[#results + 1] = all_results[index] end
        return results
    end

    local results
    results, search_error = current_page()
    if not results then return nil, search_error end
    if ui.json() then
        local values = {}
        for _, item in ipairs(results) do
            values[#values + 1] = "{" .. '"title":' .. json_string(item.title)
                .. ',"duration":' .. json_string(item.duration)
                .. ',"url":' .. json_string(item.url) .. "}"
        end
        ui.data("[" .. table.concat(values, ",") .. "]\n")
        return true
    end
    if not ui.interactive() then emit_search_page(results); return true end

    local picker_items = {}
    for index, item in ipairs(all_results) do
        picker_items[#picker_items + 1] = {
            value=tostring(index), label=item.title,
            description=item.duration ~= "?" and item.duration or ""
        }
    end
    local cache_path = write_preview_cache(all_results)
    local caps = ui.capabilities()
    local preview
    if cache_path then
        local backend = caps.sixel and "sixel" or "blocks"
        preview = {
            command=command_quote(atlas.executable) .. " --color always dl __preview " .. command_quote(cache_path) .. " {1} "
                .. backend .. " " .. caps.cell_width .. " " .. caps.cell_height,
            window="up,40%,border-bottom,nowrap",
            label=" preview "
        }
    end
    local selection, pick_error = ui.pick(picker_items, {
        multi=true,
        prompt="> ",
        header="← → pages    Tab select    Ctrl+A all",
        page_navigation=true,
        initial_index=(page - 1) * options.search_limit + 1,
        height=90,
        adaptive_height=true,
        border="rounded",
        margin="1,4%",
        padding="0,2",
        input_label=" search all results ",
        list_label=" results ",
        header_label=" navigation ",
        preview=preview
    })
    if not selection then return nil, pick_error end
    if #selection == 0 then
        ui.muted("Selection cancelled")
        return true
    end
    local selected_results = {}
    for _, value in ipairs(selection) do
        local item = all_results[tonumber(value)]
        if item then selected_results[#selected_results + 1] = item end
    end

    local chosen, choose_error = choose_media(options, #selected_results)
    if chosen == false then ui.muted("Selection cancelled"); return true end
    if not chosen then return nil, choose_error end
    for index, item in ipairs(selected_results) do
        if item and item.url ~= "" then
            local download_options = copy(options)
            download_options.search_query = nil
            download_options.playlist_mode = "single"
            download_options.playlist_items = nil
            download_options.is_playlist = false
            download_options.queue_index=index
            download_options.queue_count=#selected_results
            local ok, reason = run_download(providers, item.url, download_options)
            if not ok then return nil, item.title .. ": " .. tostring(reason) end
        end
    end
    return true
end

local function info(providers, url)
    local provider = find_provider(providers, url)
    if not provider then return nil, "supported URLs are YouTube and SoundCloud" end
    local resolved = tools()
    if not resolved.yt_dlp then return nil, resolved.problems["yt-dlp"] end
    local arguments = {
        "--ignore-config", "--encoding", "utf-8", "--no-colors", "--no-warnings", "--skip-download", "--no-playlist",
        "--print", "ATLAS_TITLE:%(title)s", "--print", "ATLAS_AUTHOR:%(uploader)s",
        "--print", "ATLAS_DURATION:%(duration_string)s", "--print", "ATLAS_ID:%(id)s"
    }
    for _, value in ipairs(provider.discovery_arguments(resolved)) do arguments[#arguments + 1] = value end
    add(arguments, "--", url)
    local result, reason = execute(resolved.yt_dlp, arguments)
    if not result then return nil, reason end
    if result.exit_code ~= 0 then return nil, useful_error(result) end
    local values = {}
    for line in ((result.stdout or "") .. "\n" .. (result.stderr or "")):gmatch("[^\r\n]+") do
        local key, value = line:match("^ATLAS_([A-Z]+):(.*)$")
        if key then values[key:lower()] = trim(value) end
    end
    if ui.json() then
        ui.data("{" .. '"provider":' .. json_string(provider.id)
            .. ',"title":' .. json_string(values.title or "")
            .. ',"author":' .. json_string(values.author or "")
            .. ',"duration":' .. json_string(values.duration or "")
            .. ',"id":' .. json_string(values.id or "") .. "}\n")
    else
        ui.heading("Media")
        ui.highlight(values.title or "Untitled")
        presentation.list({
            { "Provider", provider.name }, { "Artist", values.author or "-" },
            { "Duration", values.duration or "-" }, { "ID", values.id or "-" }
        })
    end
    return true
end

local function list_playlist(providers, url, options)
    local provider = find_provider(providers, url)
    if not provider then return nil, "supported URLs are YouTube and SoundCloud" end
    local resolved = tools()
    if not resolved.yt_dlp then return nil, resolved.problems["yt-dlp"] end
    local entries, playlist, inspect_error = inspect_playlist(provider, url, options, resolved)
    if not entries then return nil, inspect_error end
    if ui.json() then
        local values = {}
        for _, entry in ipairs(entries) do
            values[#values + 1] = "{" .. '"index":' .. entry.index .. ',"title":' .. json_string(entry.title)
                .. ',"author":' .. json_string(entry.author) .. ',"duration":' .. json_string(entry.duration) .. "}"
        end
        ui.data("[" .. table.concat(values, ",") .. "]\n")
    else
        ui.heading("Playlist", playlist.title ~= "" and playlist.title or provider.name)
        local rows = {}
        for _, entry in ipairs(entries) do
            rows[#rows + 1] = { tostring(entry.index), entry.title, entry.author ~= "" and entry.author or "-", entry.duration ~= "" and entry.duration or "-" }
        end
        ui.table({ "#", "Title", "Author", "Duration" }, rows)
        ui.muted("  " .. tostring(#entries) .. (#entries == 1 and " track" or " tracks") .. " · use --select to choose downloads")
    end
    return true
end

local function show_providers(providers)
    if ui.json() then
        local values = {}
        for _, provider in ipairs(providers) do values[#values + 1] = json_string(provider.id) end
        ui.data("[" .. table.concat(values, ",") .. "]\n")
        return true
    end
    local rows = {}
    for _, provider in ipairs(providers) do rows[#rows + 1] = { provider.name, provider.services, provider.description } end
    ui.heading("Download providers")
    ui.table({ "Provider", "Output", "Supports" }, rows)
    return true
end

local function probe(executable, argument)
    if not executable or executable == "" then return nil end
    local result = execute(executable, { argument or "--version" })
    if not result or result.exit_code ~= 0 then return nil end
    return trim(first_line(result.stdout ~= "" and result.stdout or result.stderr))
end

local function doctor()
    local resolved = tools()
    local rows, fields, ready = {}, {}, true
    local function check(name, executable, arg, optional)
        local version = probe(executable, arg)
        if not version and not optional then ready = false end
        if version then version = version:match("^%w+ version ([^%s]+)") or version end
        local status = version and "ready" or optional and "optional" or "missing"
        local reason = resolved.problems[name]
        if reason and reason:find("ambiguous", 1, true) then
            status = "ambiguous"
            executable = 'set atlas.tools["' .. name .. '"] in config.lua'
        end
        rows[#rows + 1] = {name, status, executable or "-", version or "-"}
        fields[#fields + 1] = json_string(name) .. ":" .. json_string(status)
    end
    check("yt-dlp", resolved.yt_dlp)
    check("ffmpeg", resolved.ffmpeg, "-version")
    check("ffprobe", resolved.ffprobe, "-version")
    check("fzf", atlas.which("fzf"), "--version", true)
    local js = resolved.js_runtime
    check("JavaScript", js and (js:match("^[%w_-]+:(.+)$") or js), "--version", true)
    if ui.json() then
        ui.data('{"ready":' .. tostring(ready) .. ',"tools":{' .. table.concat(fields, ",") .. '}}\n')
    else
        ui.heading("Download setup")
        ui.table({ "Component", "Status", "Path", "Version" }, rows)
    end
    return ready
end

local function update()
    local resolved = tools()
    if not resolved.yt_dlp then return nil, resolved.problems["yt-dlp"] end
    local result, reason = execute(resolved.yt_dlp, { "--ignore-config", "--update" })
    if not result then return nil, reason end
    if result.exit_code ~= 0 then return nil, useful_error(result) end
    ui.success("yt-dlp is up to date")
    return true
end

local function show_config(config, settings)
    if ui.json() then
        local fields = {}
        for _, entry in ipairs(config.keys) do
            local value = settings[entry.key]
            fields[#fields + 1] = json_string(entry.label) .. ":" ..
                (type(value) == "string" and json_string(value) or tostring(value))
        end
        ui.data("{" .. table.concat(fields, ",") .. "}\n")
        return true
    end
    ui.heading("Download configuration")
    local rows = {}
    for _, entry in ipairs(config.keys) do
        rows[#rows + 1] = { entry.label, tostring(settings[entry.key]) }
    end
    presentation.list(rows)
    ui.path(config.path)
    if ui.human() then ui.muted("  atlas dl config set <setting> <value>") end
    return true
end

local function configure(config, positional)
    local action = positional[2] or "show"
    if action == "show" then
        local settings, warnings = config.load()
        if not settings then return nil, warnings and warnings[1] end
        return show_config(config, settings)
    elseif action == "path" then
        if ui.json() then ui.data(json_string(config.path) .. "\n") else ui.path(config.path) end
        return true
    elseif action == "get" then
        if not positional[3] then return nil, "Usage: atlas download config get <setting>" end
        local value, key = config.get(positional[3])
        if value == nil then return nil, key end
        if ui.json() then
            ui.data((type(value) == "string" and json_string(value) or tostring(value)) .. "\n")
        else
            presentation.list({ { key, tostring(value) } })
        end
        return true
    elseif action == "set" then
        if #positional ~= 4 then return nil, "Usage: atlas download config set <setting> <value>" end
        local key, value = config.set(positional[3], positional[4])
        if not key then return nil, value end
        if not ui.json() then ui.success("Updated " .. key) end
        if ui.json() then
            ui.data((type(value) == "string" and json_string(value) or tostring(value)) .. "\n")
        else
            presentation.list({ { key, tostring(value) } })
        end
        return true
    elseif action == "reset" then
        if #positional > 3 then return nil, "Usage: atlas dl config reset [setting]" end
        local values, reason = config.reset(positional[3])
        if not values then return nil, reason end
        if ui.json() then return show_config(config, values) end
        ui.success(positional[3] and "Reset " .. positional[3] or "Reset download configuration")
        return true
    end
    return nil, "unknown config action '" .. action .. "'"
end

function M.register(providers, config, view)
    presentation = view
    local plugin_root = config.path:match("^(.*)[/\\][^/\\]+$")
    preview_cache_directory = join(plugin_root or ".", "cache")
    atlas.command({
        name="download",
        aliases={ "dl", "ytdl" },
        description="Download YouTube and SoundCloud media with yt-dlp",
        category="Media",
        usage="atlas download <url> [options]\n  atlas download --search <query> [options]",
        details="Downloads tracks, videos, playlists, channels, and SoundCloud sets. Search results and playlist items can be selected with fzf. Defaults live in download.ini and command options override them for one run.",
        arguments={ { name="[url]", description="A supported URL, or omit it when using --search." } },
        options={
            { name="--download", short="-d", value_name="url", description="Download a URL when it is not positional." },
            { name="--output", short="-o", value_name="directory", description="Destination directory; defaults to the Windows Music folder.", completion="path" },
            { name="--here", short="-H", description="Save this download in the current directory." },
            { name="--audio", short="-a", description="Download audio only." },
            { name="--format", short="-f", value_name="format", description="Audio format.", values={"best","mp3","m4a","opus","ogg","wav","flac"} },
            { name="--bitrate", short="-B", value_name="bitrate", description="Converted audio bitrate.", values={"320K","256K","192K","128K","0"} },
            { name="--mode", short="-M", value_name="mode", description="Choose audio or video output.", values={"audio","video"} },
            { name="--quality", short="-Q", value_name="height", description="Maximum video quality.", values={"highest","2160p","1440p","1080p","720p","480p","360p"} },
            { name="--codec", short="-C", value_name="codec", description="Preferred video codec.", values={"auto","h264","av1","vp9"} },
            { name="--container", short="-n", value_name="container", description="Merged video container.", values={"mp4","mkv","webm"} },
            { name="--filename", short="-N", value_name="style", description="Filename style.", values={"classic","basic","pretty","nerdy"} },
            { name="--playlist", short="-P", description="Download every item in a playlist or set." },
            { name="--all", short="-A", description="Download every playlist item." },
            { name="--select", short="-S", description="Choose playlist items interactively with fzf." },
            { name="--items", short="-i", value_name="indices", description="Download playlist indices or ranges, such as 1,3,5-8." },
            { name="--single", short="-I", description="Download only the URL item, ignoring its playlist." },
            { name="--browser", short="-b", value_name="browser", description="Read login cookies from a browser.", values={"brave","chrome","edge","firefox","opera","vivaldi"} },
            { name="--search", short="-s", value_name="query", description="Search media and select one or more results with fzf." },
            { name="--provider", short="-R", value_name="provider", description="Provider used by search.", values={"youtube","soundcloud","all"} },
            { name="--limit", short="-L", value_name="count", description="Search results per page, from 1 to 50." },
            { name="--page", short="-G", value_name="number", description="Open a specific search page." },
            { name="--subtitles", short="-l", value_name="languages", description="Download and embed subtitle languages." },
            { name="--no-metadata", short="-m", description="Do not embed media metadata." },
            { name="--no-thumbnail", short="-t", description="Do not embed the thumbnail." }
        },
        subcommands={
            { name="search", description="Search YouTube or SoundCloud and select downloads", arguments={{name="<query>", description="Song, artist, album, or video title."}} },
            { name="info", description="Inspect a URL without downloading it", arguments={{name="<url>", description="YouTube or SoundCloud URL."}} },
            { name="playlist", description="List every item and index in a playlist", arguments={{name="<url>", description="Playlist, set, or channel URL."}} },
            { name="config", description="Show or edit download.ini", arguments={
                { name="[action]", description="Configuration action.", values={"show","path","get","set","reset"} },
                { name="[setting]", description="Setting name.", values={"mode","filename","playlist","output","metadata","thumbnail","browser","subtitles","audio.format","audio.bitrate","video.quality","video.codec","video.container","search.provider","search.limit"} }
            } },
            { name="providers", description="List supported providers" },
            { name="doctor", description="Check yt-dlp, FFmpeg, ffprobe, fzf and JavaScript" },
            { name="update", description="Update yt-dlp on its current channel" }
        },
        examples={
            { "atlas download https://youtu.be/...", "Download a YouTube video using saved defaults." },
            { "atlas dl https://youtu.be/... -a", "Download MP3 audio at the configured bitrate." },
            { "atlas dl -s \"demo\"", "Search and choose media and output interactively." },
            { "atlas dl -s \"demo\" -G 2", "Open the second page of search results." },
            { "atlas dl -s \"demo\" -a", "Search using the saved audio format and bitrate." },
            { "atlas dl <url> --here", "Save only this download in the current directory." },
            { "atlas download <playlist> --select", "Choose multiple tracks with fzf." },
            { "atlas download <playlist> --all", "Download the complete playlist." },
            { "atlas download <playlist> -i 1,3,5-8", "Download selected indices without opening a picker." },
            { "atlas download config set video.quality highest", "Save maximum video quality as the default." },
            { "atlas download config set audio.bitrate 320K", "Save 320 kbps for converted audio." }
        },
        run=function(arguments)
            local settings, warnings = config.load()
            if not settings then ui.error("Could not load download configuration", warnings and warnings[1]); return 1 end
            if warnings and ui.human() then for _, warning in ipairs(warnings) do ui.warning(warning) end end
            local options, positional = parse(arguments, settings)
            if not options then ui.error("Invalid download options", positional); return 2 end
            local valid, validation_error = validate(options)
            if not valid then ui.error("Invalid download options", validation_error); return 2 end
            local action = positional[1]
            local ok, reason
            if action == "providers" then return show_providers(providers)
            elseif action == "doctor" then return doctor() and 0 or 1
            elseif action == "update" then ok, reason = update()
            elseif action == "config" then ok, reason = configure(config, positional)
            elseif action == "__preview" then
                return preview_search(positional[2] or "", positional[3] or "0",
                    positional[4], positional[5], positional[6]) and 0 or 1
            elseif action == "search" then
                if not positional[2] then ui.error("A search query is required", "Usage: atlas download search <query>"); return 2 end
                ok, reason = search_media(providers, table.concat(positional, " ", 2), options)
            elseif action == "info" then
                if not positional[2] then ui.error("A URL is required", "Usage: atlas download info <url>"); return 2 end
                ok, reason = info(providers, positional[2])
            elseif action == "playlist" then
                if not positional[2] then ui.error("A URL is required", "Usage: atlas download playlist <url>"); return 2 end
                ok, reason = list_playlist(providers, positional[2], options)
            else
                if options.search_query then
                    if #positional > 0 then options.search_query = options.search_query .. " " .. table.concat(positional, " ") end
                    ok, reason = search_media(providers, options.search_query, options)
                    if not ok then presentation.failure(reason, "Search or download failed"); return 1 end
                    return 0
                end
                if #positional > (options.url and 0 or 1) then
                    ui.error("Pass one URL per download, or use --search <query>"); return 2
                end
                local url = options.url or action
                if not url then ui.error("A URL is required", "Usage: atlas download <url> [options]"); return 2 end
                ok, reason = run_download(providers, url, options)
            end
            if not ok then presentation.failure(reason); return 1 end
            return 0
        end
    })
end

return M
