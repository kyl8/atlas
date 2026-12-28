local soundcloud = {
    id = "soundcloud",
    name = "SoundCloud",
    description = "Tracks, private share links, profiles, sets, and playlists",
    services = "audio",
    search_flat = true
}

local function host(url)
    local value = url:match("^https?://([^/%?#]+)")
    if not value then return nil end
    return value:lower():gsub(":%d+$", "")
end

local function domain(value, expected)
    return value == expected or value:sub(-(expected:len() + 1)) == "." .. expected
end

function soundcloud.matches(url)
    local value = host(url)
    return value ~= nil and (domain(value, "soundcloud.com") or value == "snd.sc")
end

function soundcloud.likely_playlist(url)
    local value = host(url)
    return value == "on.soundcloud.com" or value == "snd.sc"
        or url:lower():find("/sets/", 1, true) ~= nil
end

function soundcloud.audio_only()
    return true
end

function soundcloud.arguments(_, options)
    local args = { "-f", "ba/b", "-x", "--audio-format", options.format }
    if options.format ~= "best" then
        args[#args + 1] = "--audio-quality"
        args[#args + 1] = options.audio_bitrate
    end
    return args
end

function soundcloud.discovery_arguments()
    return {}
end

function soundcloud.search_query(query, limit)
    return "scsearch" .. tostring(limit) .. ":" .. query
end

function soundcloud.preview_url(item)
    if item.thumbnail == "" then return nil end
    return item.thumbnail
end

function soundcloud.filename(_, options)
    local title = "%(title).160B - %(uploader).70B"
    if options.filename == "classic" then
        return "soundcloud_%(id)s_audio.%(ext)s"
    elseif options.filename == "basic" then
        return title .. ".%(ext)s"
    elseif options.filename == "nerdy" then
        return title .. " (soundcloud, %(id)s).%(ext)s"
    end
    return title .. " (soundcloud).%(ext)s"
end

return soundcloud
