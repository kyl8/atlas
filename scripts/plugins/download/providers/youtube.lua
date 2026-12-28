local youtube = {
    id = "youtube",
    name = "YouTube",
    description = "Videos, Shorts, live archives, playlists, channels, and YouTube Music",
    services = "video + audio",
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

function youtube.matches(url)
    local value = host(url)
    return value ~= nil and (value == "youtu.be" or domain(value, "youtube.com")
        or domain(value, "youtube-nocookie.com"))
end

function youtube.likely_playlist(url)
    local lowered = url:lower()
    return lowered:find("[?&]list=", 1) ~= nil
        or lowered:find("/playlist", 1, true) ~= nil
        or lowered:find("/channel/", 1, true) ~= nil
        or lowered:find("/user/", 1, true) ~= nil
        or lowered:find("/c/", 1, true) ~= nil
        or lowered:find("/@", 1, true) ~= nil
end

function youtube.audio_only(url, options)
    return options.audio or options.mode == "audio" or host(url) == "music.youtube.com"
end

local function video_selector(options)
    local height = options.quality ~= "highest" and tonumber(options.quality:match("^(%d+)p$")) or nil
    local limit = height and "[height<=" .. height .. "]" or ""
    local codec_filter = ""
    if options.codec == "h264" then codec_filter = "[vcodec^=avc1]"
    elseif options.codec == "av1" then codec_filter = "[vcodec^=av01]"
    elseif options.codec == "vp9" then codec_filter = "[vcodec^=vp]" end
    local selector = "bv*" .. limit .. "+ba/b" .. limit
    if codec_filter ~= "" then
        selector = "bv*" .. limit .. codec_filter .. "+ba/b" .. limit .. codec_filter .. "/" .. selector
    end
    return selector
end

function youtube.arguments(url, options, tools)
    local args = {}
    if youtube.audio_only(url, options) then
        args[#args + 1] = "-f"
        args[#args + 1] = "ba/b"
        args[#args + 1] = "-x"
        args[#args + 1] = "--audio-format"
        args[#args + 1] = options.format
        if options.format ~= "best" then
            args[#args + 1] = "--audio-quality"
            args[#args + 1] = options.audio_bitrate
        end
    else
        args[#args + 1] = "-f"
        args[#args + 1] = video_selector(options)
        args[#args + 1] = "--merge-output-format"
        args[#args + 1] = options.container
    end
    if tools.js_runtime then
        args[#args + 1] = "--js-runtimes"
        args[#args + 1] = tools.js_runtime
        args[#args + 1] = "--remote-components"
        args[#args + 1] = "ejs:github"
    end
    return args
end

function youtube.discovery_arguments(tools)
    if not tools.js_runtime then return {} end
    return { "--js-runtimes", tools.js_runtime, "--remote-components", "ejs:github" }
end

function youtube.search_query(query, limit)
    return "ytsearch" .. tostring(limit) .. ":" .. query
end

function youtube.accept_search_item(item)
    return item.url:find("youtube.com/watch", 1, true) ~= nil
        or item.url:find("youtube.com/shorts/", 1, true) ~= nil
        or item.url:find("youtu.be/", 1, true) ~= nil
end

function youtube.preview_url(item)
    if item.id == "" then return nil end
    return "https://i.ytimg.com/vi/" .. item.id .. "/maxresdefault.jpg"
end

function youtube.preview_fallback_url(item)
    if item.id == "" then return nil end
    return "https://i.ytimg.com/vi/" .. item.id .. "/hqdefault.jpg"
end

function youtube.filename(url, options)
    local audio = youtube.audio_only(url, options)
    local title = "%(title).150B - %(uploader).60B"
    if options.filename == "classic" then
        return audio and "youtube_%(id)s_audio.%(ext)s"
            or "youtube_%(id)s_%(resolution)s_%(vcodec)s.%(ext)s"
    elseif options.filename == "basic" then
        return title .. ".%(ext)s"
    elseif options.filename == "nerdy" then
        return audio and title .. " (youtube, %(id)s).%(ext)s"
            or title .. " (%(resolution)s, %(vcodec)s, youtube, %(id)s).%(ext)s"
    end
    return audio and title .. " (youtube).%(ext)s"
        or title .. " (%(resolution)s, %(vcodec)s, youtube).%(ext)s"
end

return youtube
