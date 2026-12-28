local M = {}

local fs = atlas.fs

local keys = {
    { key="mode", label="mode" },
    { key="filename", label="filename" },
    { key="playlist", label="playlist" },
    { key="output", label="output" },
    { key="metadata", label="metadata" },
    { key="thumbnail", label="thumbnail" },
    { key="browser", label="browser" },
    { key="subtitles", label="subtitles" },
    { key="audio_format", label="audio.format" },
    { key="audio_bitrate", label="audio.bitrate" },
    { key="video_quality", label="video.quality" },
    { key="video_codec", label="video.codec" },
    { key="video_container", label="video.container" },
    { key="search_provider", label="search.provider" },
    { key="search_limit", label="search.limit" }
}

local defaults = {
    mode="video",
    filename="basic",
    playlist="ask",
    output="music",
    metadata=true,
    thumbnail=true,
    browser="",
    subtitles="",
    audio_format="mp3",
    audio_bitrate="320K",
    video_quality="highest",
    video_codec="auto",
    video_container="mp4",
    search_provider="youtube",
    search_limit=5
}

local choices = {
    mode={ video=true, audio=true },
    filename={ classic=true, basic=true, pretty=true, nerdy=true },
    playlist={ ask=true, all=true, single=true },
    audio_format={ best=true, mp3=true, m4a=true, opus=true, ogg=true, wav=true, flac=true },
    audio_bitrate={ ["0"]=true, ["128K"]=true, ["192K"]=true, ["256K"]=true, ["320K"]=true },
    video_quality={ highest=true, ["2160p"]=true, ["1440p"]=true, ["1080p"]=true,
        ["720p"]=true, ["480p"]=true, ["360p"]=true, ["240p"]=true, ["144p"]=true },
    video_codec={ auto=true, h264=true, av1=true, vp9=true },
    video_container={ mp4=true, mkv=true, webm=true },
    search_provider={ youtube=true, soundcloud=true, all=true }
}

local aliases = {
    quality="video_quality", default_quality="video_quality",
    format="audio_format", default_format="audio_format",
    bitrate="audio_bitrate", audio_quality="audio_bitrate",
    codec="video_codec", container="video_container",
    default_mode="mode", filename_style="filename", playlist_mode="playlist",
    provider="search_provider", limit="search_limit"
}

local section_keys = {
    audio={ format="audio_format", bitrate="audio_bitrate", quality="audio_bitrate" },
    video={ quality="video_quality", codec="video_codec", container="video_container" },
    search={ provider="search_provider", limit="search_limit" }
}

local function trim(value)
    return (value or ""):match("^%s*(.-)%s*$")
end

local function copy(source)
    local result = {}
    for key, value in pairs(source) do result[key] = value end
    return result
end

local function key_name(value)
    local key = trim(tostring(value)):lower():gsub("[%s%.%-]+", "_")
    return aliases[key] or key
end

local function normalize(key, value)
    key = key_name(key)
    if tostring(value):find("[%z\r\n]") then return nil, nil, "settings must fit on one line" end
    if defaults[key] == nil then return nil, nil, "unknown setting '" .. key .. "'" end
    if key == "metadata" or key == "thumbnail" then
        if type(value) == "boolean" then return key, value end
        local lowered = trim(tostring(value)):lower()
        if lowered == "true" or lowered == "yes" or lowered == "on" or lowered == "1" then return key, true end
        if lowered == "false" or lowered == "no" or lowered == "off" or lowered == "0" then return key, false end
        return nil, nil, key .. " must be true or false"
    end
    if key == "search_limit" then
        local parsed = tonumber(trim(tostring(value)))
        if not parsed or parsed % 1 ~= 0 or parsed < 1 or parsed > 50 then
            return nil, nil, "search.limit must be an integer from 1 to 50"
        end
        return key, parsed
    end
    local normalized = trim(tostring(value))
    if key == "video_quality" then
        normalized = normalized:lower()
        if normalized == "best" or normalized == "max" then normalized = "highest" end
        if normalized:match("^%d+$") then normalized = normalized .. "p" end
    elseif key == "audio_bitrate" then
        normalized = normalized:upper()
        if normalized == "BEST" or normalized == "HIGHEST" or normalized == "MAX" then normalized = "0" end
        if normalized:match("^%d+$") and normalized ~= "0" then normalized = normalized .. "K" end
    elseif choices[key] then
        normalized = normalized:lower()
    end
    if choices[key] and not choices[key][normalized] then
        return nil, nil, "invalid " .. key:gsub("_", ".") .. " '" .. normalized .. "'"
    end
    if key == "output" and normalized == "" then normalized = "current" end
    return key, normalized
end

local function parse(source)
    local values = copy(defaults)
    local warnings = {}
    source = (source or ""):gsub("^\239\187\191", "")
    local section = "download"
    for raw in (source or ""):gmatch("[^\r\n]+") do
        local line = trim(raw)
        if line ~= "" and line:sub(1, 1) ~= ";" and line:sub(1, 1) ~= "#" then
            local heading = line:match("^%[([^%]]+)%]$")
            if heading then
                section = heading:lower()
            else
                local raw_key, value = line:match("^([^=]+)=(.*)$")
                if not raw_key then
                    warnings[#warnings + 1] = "ignored malformed line: " .. line
                else
                    local trimmed_key = trim(raw_key):lower():gsub("[%s%-]+", "_")
                    local mapped = section_keys[section] and section_keys[section][trimmed_key]
                    local key = mapped or ((section == "download" or section == "defaults") and trimmed_key or nil)
                    if key then
                        local normalized_key, normalized_value, reason = normalize(key, value)
                        if normalized_key then values[normalized_key] = normalized_value
                        else warnings[#warnings + 1] = reason end
                    end
                end
            end
        end
    end
    return values, warnings
end

local function serialize(values)
    local lines = {
        "[download]",
        "mode = " .. values.mode,
        "filename = " .. values.filename,
        "playlist = " .. values.playlist,
        "output = " .. values.output,
        "metadata = " .. tostring(values.metadata),
        "thumbnail = " .. tostring(values.thumbnail),
        "browser = " .. values.browser,
        "subtitles = " .. values.subtitles,
        "",
        "[audio]",
        "format = " .. values.audio_format,
        "bitrate = " .. values.audio_bitrate,
        "",
        "[video]",
        "quality = " .. values.video_quality,
        "codec = " .. values.video_codec,
        "container = " .. values.video_container,
        "",
        "[search]",
        "provider = " .. values.search_provider,
        "limit = " .. tostring(values.search_limit)
    }
    return table.concat(lines, "\n") .. "\n"
end

function M.new(path)
    local config = { path=path, defaults=copy(defaults), keys=keys }

    local function read()
        if fs.exists(path) ~= true then return "" end
        local source, reason = fs.read(path)
        if not source then return nil, reason end
        return source
    end

    local function save(values, expected)
        return fs.write_atomic(path, serialize(values), expected or "")
    end

    function config.load()
        local source, reason = read()
        if source == nil then return nil, { reason } end
        local values, warnings = parse(source)
        local custom = atlas.download or {}
        for key, value in pairs(custom) do
            if defaults[key_name(key)] ~= nil then
                local normalized_key, normalized_value, warning = normalize(key, value)
                if normalized_key then values[normalized_key] = normalized_value
                else warnings[#warnings + 1] = warning end
            end
        end
        return values, warnings
    end

    function config.set(key, value)
        local normalized_key, normalized_value, reason = normalize(key, value)
        if not normalized_key then return nil, reason end
        local source, read_reason = read()
        if source == nil then return nil, read_reason end
        local values, warnings = parse(source)
        if #warnings > 0 then return nil, "Fix download.ini before editing it: " .. warnings[1] end
        values[normalized_key] = normalized_value
        local saved, save_reason = save(values, source)
        if not saved then return nil, save_reason end
        return normalized_key:gsub("_", "."), normalized_value
    end

    function config.reset(key)
        local source, read_reason = read()
        if source == nil then return nil, read_reason end
        local values, warnings = parse(source)
        if key and key ~= "all" then
            if #warnings > 0 then return nil, "Fix download.ini before editing it: " .. warnings[1] end
            local normalized = key_name(key)
            if defaults[normalized] == nil then return nil, "unknown setting '" .. normalized .. "'" end
            values[normalized] = defaults[normalized]
        else
            values = copy(defaults)
        end
        local saved, save_reason = save(values, source)
        if not saved then return nil, save_reason end
        return values
    end

    function config.get(key)
        local values, warnings = config.load()
        if not values then return nil, warnings and warnings[1] end
        if not key then return values, warnings end
        local normalized = key_name(key)
        if defaults[normalized] == nil then return nil, "unknown setting '" .. normalized .. "'" end
        return values[normalized], normalized:gsub("_", ".")
    end

    return config
end

return M
