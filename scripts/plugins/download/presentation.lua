local M = {}
local ui = atlas.ui

function M.list(rows)
    local values = {}
    for _, row in ipairs(rows) do
        values[#values + 1] = { { value=row[1], style="muted" }, row[2] }
    end
    ui.list(values)
end

function M.pick(items, title, header, multi)
    return ui.pick(items, {
        multi=multi or false, page_navigation=multi or false,
        prompt="> ", height=65, adaptive_height=true,
        border="rounded", border_label=" " .. title .. " ",
        margin="1,4%", padding="0,2", header=header or "",
        footer=multi and "Tab mark · Ctrl+A all · Enter · Esc"
            or "Enter choose · Esc cancel"
    })
end

function M.media(options)
    if options.audio then
        local format = options.format == "best" and "original format" or options.format:upper()
        local quality = (options.format == "best" or options.audio_bitrate == "0")
            and "best available" or options.audio_bitrate:gsub("K$", " kbps")
        return "Audio · " .. format .. " · " .. quality
    end
    return "Video · " .. options.container:upper() .. " · "
        .. (options.quality == "highest" and "highest available" or options.quality)
end

function M.start(provider, options, destination)
    if not ui.human() then return end
    ui.heading("Download", provider)
    local rows = { { "Output", M.media(options) }, { "Folder", { value=destination, style="path" } } }
    if options.queue_count and options.queue_count > 1 then
        rows[#rows + 1] = { "Queue", options.queue_index .. " / " .. options.queue_count }
    end
    M.list(rows)
    ui.muted("  Ctrl+C stops the download")
end

function M.transfer()
    local transfer = { spinner=nil, meter=nil, phase=nil, stream=nil, title=nil }
    function transfer.stop()
        if transfer.spinner then transfer.spinner:finish(); transfer.spinner=nil end
        if transfer.meter then transfer.meter:finish(); transfer.meter=nil end
    end
    function transfer.activity(label)
        if transfer.phase == label and transfer.spinner then return end
        transfer.stop()
        transfer.phase=label
        transfer.spinner=ui.spinner(label)
    end
    function transfer.item(title, index, count)
        transfer.stop()
        transfer.stream=nil
        transfer.title=title
        if ui.human() and title ~= "" then
            ui.section(title, index and count and ("Track " .. index .. " / " .. count) or "")
        end
        transfer.activity("Preparing media")
    end
    function transfer.progress(snapshot, stream)
        if snapshot.total == 0 then transfer.activity("Downloading · size unknown"); return end
        if transfer.stream ~= stream or not transfer.meter then
            transfer.stop()
            transfer.stream=stream
            transfer.phase="Downloading"
            transfer.meter=ui.progress(snapshot.label)
        end
        transfer.meter:update(snapshot)
    end
    transfer.activity("Reading source")
    return transfer
end

function M.finish(provider, options, streamed, destination, file_size, elapsed)
    local count = #streamed.files
    if ui.json() then return end
    if not ui.human() then
        for _, path in ipairs(streamed.files) do ui.data(path .. "\n") end
        return
    end
    ui.success(streamed.already_downloaded and "Already in your library"
        or (count == 1 and "Download saved" or count .. " downloads saved"))
    local rows = {}
    if count == 1 then
        if streamed.title then rows[#rows + 1] = { "Title", streamed.title } end
        if streamed.author then rows[#rows + 1] = { "Artist", streamed.author } end
        rows[#rows + 1] = { "File", { value=streamed.files[1], style="path" } }
    else
        rows[#rows + 1] = { "Files", tostring(count) }
        rows[#rows + 1] = { "Folder", { value=destination, style="path" } }
    end
    local completion = file_size and (ui.format_size(file_size) .. " · ") or ""
    rows[#rows + 1] = { "Completed", completion .. ui.format_duration(elapsed) }
    M.list(rows)
end

function M.failure(reason, title)
    local text = tostring(reason or "Unknown error")
    if text:lower():find("cancel", 1, true) then
        ui.warning("Download stopped")
        if ui.human() then ui.muted("  Saved files remain. Run the same command to retry unfinished downloads.") end
        return
    end
    ui.error(title or "Download failed", text)
    if not ui.human() then return end
    local lowered = text:lower()
    local hint
    if lowered:find("ffmpeg", 1, true) or lowered:find("yt-dlp was not found", 1, true) then
        hint="Check dependencies with atlas dl doctor."
    elseif lowered:find("sign in", 1, true) or lowered:find("private", 1, true)
        or lowered:find("login", 1, true) then
        hint="For media you can access, try --browser brave (or your browser)."
    elseif lowered:find("timed out", 1, true) or lowered:find("connection", 1, true)
        or lowered:find("network", 1, true) then
        hint="Check your connection, then run the same command again."
    elseif lowered:find("permission", 1, true) or lowered:find("access is denied", 1, true) then
        hint="Choose a writable destination with -o <directory>."
    elseif lowered:find("format", 1, true) then
        hint="Try --quality highest, or audio-only with -a."
    end
    if hint then ui.muted("  " .. hint) end
end

return M
