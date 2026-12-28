local M = {}
local fs, ui = atlas.fs, atlas.ui
local formats = {mp3=true, flac=true, opus=true, ogg=true, m4a=true, mp4=true, aac=true, wav=true, webm=true}

function M.scan(root)
    local items, pending, visited = {}, {{path=root, depth=0}}, {}
    local directories, skipped = 0, 0
    while #pending > 0 do
        local directory = table.remove(pending)
        local key = directory.path:gsub("\\", "/"):lower():gsub("/+$", "")
        if not visited[key] then
            visited[key] = true
            directories = directories + 1
            if directories > 10000 then return nil, "Library scan limit reached; choose a smaller library with atlas kew path" end
            local entries, reason = fs.files(directory.path)
            if not entries and directory.depth == 0 then return nil, reason end
            if not entries then skipped=skipped + 1 end
            for _, entry in ipairs(entries or {}) do
                if entry.is_directory then
                    if directory.depth < 32 then pending[#pending + 1]={path=entry.path, depth=directory.depth + 1}
                    else skipped=skipped + 1 end
                else
                    local extension = (entry.extension or ""):gsub("^%.", ""):lower()
                    if formats[extension] then
                        local parent = entry.path:match("^(.*)[/\\][^/\\]+$") or root
                        local folder = parent:sub(#root + 1):gsub("^[\\/]+", ""):gsub("\\", "/")
                        items[#items + 1]={value=entry.path, label=entry.name:gsub("%.[^.]+$", ""),
                            description=folder ~= "" and folder or extension:upper()}
                    end
                end
            end
        end
    end
    table.sort(items, function(a,b)
        local left, right = a.label:lower(), b.label:lower()
        return left == right and a.value < b.value or left < right
    end)
    return items, nil, skipped
end

local function emit_matches(items, query, exact)
    local input = {}
    for index, item in ipairs(items) do
        input[#input + 1]=index .. "\t" .. item.label:gsub("[\r\n\t]", " ") .. "\t" .. item.description:gsub("[\r\n\t]", " ")
    end
    local executable = atlas.which("fzf")
    local args = {"--filter=" .. query, "--delimiter=\t", "--nth=2.."}
    if exact then args[#args + 1]="--exact" end
    local filtered = executable and atlas.exec(executable, args, {spinner=false, stdin=table.concat(input,"\n"), collect_stderr=false})
    local matches = {}
    if filtered and (filtered.exit_code == 0 or filtered.exit_code == 1) then
        for line in filtered.stdout:gmatch("[^\r\n]+") do
            local index = tonumber(line:match("^(%d+)\t"))
            if index and items[index] then matches[#matches + 1]=items[index] end
        end
    else
        for _, item in ipairs(items) do
            if (item.label .. " " .. item.description):lower():find(query:lower(),1,true) then matches[#matches + 1]=item end
        end
    end
    if ui.json() then
        local paths = {}
        for _, item in ipairs(matches) do paths[#paths + 1] = atlas.json_string(item.value) end
        ui.data("[" .. table.concat(paths, ",") .. "]\n")
    else
        for _, item in ipairs(matches) do ui.data(item.value .. "\n") end
    end
    if #matches == 0 then ui.warning("No matching tracks in the local library") end
    return false
end

function M.choose(root, query, exact, preview)
    local loading = ui.spinner("Reading music library")
    local items, reason, skipped = M.scan(root)
    loading:finish()
    if not items then return nil, reason end
    if #items == 0 then
        if ui.json() then ui.data("[]\n"); return false end
        ui.warning("The music library has no supported tracks")
        if ui.human() then
            ui.path(root)
            ui.muted("  Change it with atlas kew path <directory>.")
        end
        return false
    end
    if skipped > 0 and ui.human() then ui.muted("  Some subfolders could not be read.") end
    if not ui.interactive() then return emit_matches(items, query, exact) end
    local selected, pick_reason = ui.pick(items, {
        multi=true, query=exact and ("'" .. query) or query,
        prompt="> ", height_lines=14, adaptive_height=false, page_navigation=true,
        border="rounded", border_label=" Play music ", margin="1,16%", padding="0,2",
        header=#items .. " tracks · type to filter",
        footer="Tab mark · Enter play · Esc",
        preview=preview.options(items)
    })
    if not selected then return nil, pick_reason end
    if #selected == 0 then ui.muted("Playback cancelled"); return false end
    return selected
end

return M
