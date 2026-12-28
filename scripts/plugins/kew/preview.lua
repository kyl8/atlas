local M = {}
local fs, ui = atlas.fs, atlas.ui
local cache = (atlas.getenv("USERPROFILE") or ""):gsub("\\", "/") .. "/.atlas/plugins/kew/cache"

local function hash(value)
    local result = 2166136261
    for index=1,#value do result=((result ~ value:byte(index)) * 16777619) & 0xffffffff end
    return string.format("%08x",result)
end

local function quote(value)
    return '"' .. value:gsub('"','""') .. '"'
end

function M.options(items)
    if not fs.mkdir(cache) then return nil end
    local rows = {}
    for _,item in ipairs(items) do rows[#rows + 1]=item.value end
    local contents=table.concat(rows,"\n") .. "\n"
    local name="preview-" .. hash(contents) .. ".tsv"
    local path=cache .. "/" .. name
    if not fs.exists(path) and not fs.write_atomic(path,contents,"") then return nil end
    local caps=ui.capabilities()
    local executable = atlas.executable
    return {
        command=quote(executable) .. " --color always kew __preview " .. name .. " {1} "
            .. (caps.sixel and "sixel" or "blocks") .. " " .. caps.cell_width .. " " .. caps.cell_height,
        window="right,34%,border-left,nowrap,noinfo,<24(up,3,border-bottom,noinfo)",
        label=" cover "
    }
end

local function cover(track)
    local directory=cache .. "/covers"
    if not fs.mkdir(directory) then return nil end
    local image=directory .. "/" .. hash(track:lower():gsub("\\","/")) .. ".png"
    if fs.exists(image) then return image end
    local ffmpeg = atlas.which("ffmpeg")
    local result = ffmpeg and atlas.exec(ffmpeg, {
        "-nostdin", "-v", "error", "-i", track, "-map", "0:v:0", "-frames:v", "1",
        "-an", "-c:v", "png", "-f", "image2pipe", "pipe:1"
    }, {spinner=false, collect_stderr=false})
    if result and result.exit_code == 0 and #result.stdout > 0 and #result.stdout <= 16777216 then
        if fs.write_atomic(image,result.stdout,"") or fs.exists(image) then return image end
    end
    local parent=track:match("^(.*)[/\\][^/\\]+$") or ""
    local stem=track:gsub("%.[^./\\]+$", "")
    for _,candidate in ipairs({stem .. ".jpg", stem .. ".png", parent .. "/cover.jpg",
        parent .. "/cover.png", parent .. "/folder.jpg", parent .. "/front.jpg"}) do
        if fs.exists(candidate) then return candidate end
    end
end

function M.render(name, requested, backend, cell_width, cell_height)
    if not name:match("^preview%-%x%x%x%x%x%x%x%x%.tsv$") then return end
    local index=tonumber(requested)
    if not index or index < 0 or index % 1 ~= 0 then return end
    atlas.sleep(250)
    local source=fs.read(cache .. "/" .. name)
    if not source then return end
    local current,track=0,nil
    for line in source:gmatch("[^\r\n]+") do
        if current == index then track=line; break end
        current=current + 1
    end
    if not track or not fs.exists(track) then return end
    local image=cover(track)
    local columns=tonumber(atlas.getenv("FZF_PREVIEW_COLUMNS")) or 34
    local lines=tonumber(atlas.getenv("FZF_PREVIEW_LINES")) or 12
    if image then
        local rendered=ui.image(image, {
            max_width=math.max(1,math.min(40,columns - 2)),
            max_height=math.max(1,math.min(10,lines - (backend == "sixel" and 0 or 1))),
            backend=backend == "sixel" and "sixel" or "blocks",
            cell_width=tonumber(cell_width), cell_height=tonumber(cell_height),
            pixel_scale=1.25, viewport_width=columns, center=true
        })
        if rendered and rendered.native then return end
    end
    ui.highlight((track:match("([^/\\]+)$") or track):gsub("%.[^.]+$", ""))
    if not image then ui.muted("No cover available") end
end

return M
