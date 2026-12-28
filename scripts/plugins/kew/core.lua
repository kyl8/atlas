local M = {}
local ui = atlas.ui
local fs = atlas.fs

local function strip_ansi(value)
    return (value or ""):gsub("\27%[[0-9;?]*[ -/]*[@-~]", "")
end

local function join(left, right)
    return left:gsub("[\\/]+$", "") .. "/" .. right
end

local function exists(path)
    return path and path ~= "" and fs.exists(path) == true
end

local function run(executable, arguments, attached)
    local options = { spinner=false }
    if attached then
        options.capture_stdout = false
        options.capture_stderr = false
    end
    local result, reason = atlas.exec(executable, arguments, options)
    if not result then return nil, reason end
    if result.exit_code ~= 0 then
        local detail = (result.stderr or ""):match("^%s*(.-)%s*$")
        return nil, detail ~= "" and detail or "kew exited with code " .. result.exit_code
    end
    return result
end

local function candidates(settings)
    local tools = atlas.tools or {}
    local root = atlas.tools_dir or ""
    local local_app = atlas.getenv("LOCALAPPDATA") or ""
    local program_files = atlas.getenv("ProgramFiles") or ""
    return {
        settings.executable or "",
        tools.kew or "",
        root ~= "" and join(root, "kew/kew.exe") or "",
        root ~= "" and join(root, "kew.exe") or "",
        local_app ~= "" and join(local_app, "Microsoft/WinGet/Links/kew.exe") or "",
        local_app ~= "" and join(local_app, "Programs/kew/kew.exe") or "",
        program_files ~= "" and join(program_files, "kew/kew.exe") or ""
    }
end

local function find_executable(settings)
    for _, candidate in ipairs(candidates(settings)) do
        if exists(candidate) and not fs.is_dir(candidate) then return fs.resolve(candidate) end
    end
    return atlas.which("kew")
end

local function ensure_directory(path)
    local resolved, reason = fs.resolve(path)
    if not resolved then return nil, reason end
    if not exists(resolved) then
        local created, create_reason = fs.mkdir(resolved)
        if not created then return nil, create_reason end
    end
    local directory, directory_reason = fs.is_dir(resolved)
    if not directory then return nil, directory_reason or "path is not a directory" end
    return resolved
end

local function sync_library(executable, library)
    local appdata = atlas.getenv("APPDATA")
    local path = appdata and join(appdata, "kew/kewrc")
    local function directory_key(value)
        return value and value:gsub("\\", "/"):gsub("/+$", ""):lower()
    end
    local function current_path()
        local source = path and fs.read(path)
        return source and ("\n" .. source):match("\npath=([^\r\n]*)")
    end
    if directory_key(current_path()) == directory_key(library) then return true end
    for attempt = 1, 2 do
        local configured, reason = run(executable, { "path", library }, false)
        if not configured then return nil, reason end
        if not path or directory_key(current_path()) == directory_key(library) then return true end
    end
    return nil, "Kew did not save the library path; run atlas kew setup"
end

local function configure_library(config, settings, requested)
    local library, reason = ensure_directory(requested)
    if not library then return nil, reason end
    local executable = find_executable(settings)
    if executable then
        local configured, configure_reason = sync_library(executable, library)
        if not configured then return nil, configure_reason end
        settings.executable = executable
    end
    settings.library = library
    local saved, save_reason = config.save(settings)
    if not saved then return nil, save_reason end
    return settings
end

local function setup(config, settings)
    local executable = find_executable(settings)
    if not executable then
        ui.info("Installing Kew through Windows Package Manager")
        local installed, install_reason = run("winget", {
            "install", "--id", "Ravachol.kew", "-e", "--silent",
            "--accept-package-agreements", "--accept-source-agreements"
        }, true)
        if not installed then return nil, install_reason end
        executable = find_executable(settings)
        if not executable then
            return nil, "Kew was installed but kew.exe was not found; set player.executable in kew.ini"
        end
    end
    settings.executable = executable
    local configured, reason = configure_library(config, settings, settings.library)
    if not configured then return nil, reason end
    ui.success("Kew is ready")
    ui.table({ "Setting", "Value" }, {
        { "Executable", { value=executable, style="path" } },
        { "Library", { value=configured.library, style="path" } }
    })
    return true
end

local function doctor(config, settings)
    local executable = find_executable(settings)
    local library = fs.resolve(settings.library)
    local version
    if executable then
        local result = run(executable, { "--version" }, false)
        if result then version = strip_ansi(result.stdout):match("kew version:%s*([%d.]+)") or "installed" end
    end
    local folder = library and fs.is_dir(library) == true
    if ui.json() then
        ui.data('{"player":' .. (version and atlas.json_string(version) or "null")
            .. ',"library":' .. tostring(folder == true)
            .. ',"configured":' .. tostring(exists(config.path)) .. '}\n')
    else
        ui.heading("Kew", "Dependency status")
        ui.table({ "Component", "Status", "Path" }, {
            { "Player", version or (executable and "failed" or "missing"), executable or "run atlas kew setup" },
            { "Library", folder and "ready" or "missing", library or settings.library },
            { "Config", exists(config.path) and "ready" or "defaults", config.path }
        })
    end
    return version ~= nil and folder
end

local function playlist_path(settings, name)
    if not name or name:match("^%s*$") then return nil, "playlist name is required" end
    local stem = name:lower():match("^[^.]*")
    if name:find("[%c]") or name:find("[. ]$") or stem:match("^com%d$") or stem:match("^lpt%d$")
        or stem == "nul" or stem == "prn" or stem == "con" or stem == "aux" then
        return nil, "invalid Windows playlist name"
    end
    if name:find('[<>:"/\\|%?%*]') then return nil, "playlist name contains invalid characters" end
    return join(settings.library, name .. ".m3u8")
end

local function playlist_entries(arguments, first)
    local lines = {}
    for index = first, #arguments do
        local paths = { arguments[index] }
        if arguments[index]:find("[%*%?]") then
            local found, reason = fs.glob(arguments[index])
            if not found then return nil, reason end
            if #found == 0 then return nil, "no files match " .. arguments[index] end
            paths = found
        end
        for _, path in ipairs(paths) do
            local resolved, reason = fs.resolve(path)
            if not resolved then return nil, reason end
            if not exists(resolved) or fs.is_dir(resolved) then
                return nil, "track is not a file: " .. resolved
            end
            lines[#lines + 1] = resolved:gsub("\\", "/")
        end
    end
    return lines
end

local function playlists(settings, arguments)
    local action = arguments[2] or "list"
    if action == "list" then
        local files, reason = fs.glob(join(settings.library, "*.m3u*"))
        if not files then return nil, reason end
        local rows, paths = {}, {}
        for _, path in ipairs(files) do
            if path:lower():match("%.m3u8?$") and not fs.is_dir(path) then
                local name = path:match("([^/\\]+)%.[^.]+$")
                rows[#rows + 1] = { name, { value=path, style="path" } }
                paths[#paths + 1] = atlas.json_string(path)
            end
        end
        if ui.json() then ui.data("[" .. table.concat(paths, ",") .. "]\n"); return true end
        ui.heading("Playlists")
        ui.table({ "Name", "File" }, rows)
        return true
    end

    local name = arguments[3]
    if action == "play" then
        if not name then return nil, "Usage: atlas kew playlist play <name>" end
        return "play", { "list", name }
    end
    if action ~= "create" and action ~= "add" then
        name = action
        return "play", { "list", name }
    end

    local path, path_reason = playlist_path(settings, name)
    if not path then return nil, path_reason end
    if action == "add" then
        if #arguments < 4 then return nil, "Usage: atlas kew playlist add <name> <files...>" end
        if not exists(path) then return nil, "playlist not found; create it first" end
    end
    local entries, entry_reason = playlist_entries(arguments, 4)
    if not entries then return nil, entry_reason end
    if action == "create" then
        local folder, reason = ensure_directory(settings.library)
        if not folder then return nil, reason end
    end
    local previous = ""
    if exists(path) then
        if action == "create" then return nil, "playlist already exists; use playlist add" end
        local read_reason
        previous, read_reason = fs.read(path)
        if not previous then return nil, read_reason end
    end
    local source = previous ~= "" and previous or "#EXTM3U\n"
    if #entries > 0 then source = source:gsub("\n?$", "\n") .. table.concat(entries, "\n") .. "\n" end
    local saved, save_reason = fs.write_atomic(path, source, previous)
    if not saved then return nil, save_reason end
    if ui.json() then ui.data(atlas.json_string(path) .. "\n"); return true end
    ui.success((action == "create" and "Created " or "Updated ") .. name)
    ui.path(path)
    return true
end

local function parse(arguments)
    local options = { passthrough={}, flags={} }
    local positional = {}
    local index = 1
    while index <= #arguments do
        local value = arguments[index]
        if value == "--" then
            for rest=index + 1,#arguments do positional[#positional + 1]=arguments[rest] end
            break
        elseif value == "--play" then
            if index == #arguments then return nil, "--play requires a path or search query" end
            options.play = arguments[index + 1]
            index = index + 2
        elseif value == "--no-cover" or value == "--no-ui" or value == "--exact"
            or value == "--shuffle" or value == "--quit-on-stop" then
            local translated = {
                ["--no-cover"]="--nocover", ["--no-ui"]="--noui",
                ["--exact"]="--exact", ["--shuffle"]="shuffle",
                ["--quit-on-stop"]="--quitonstop"
            }
            options.passthrough[#options.passthrough + 1] = translated[value]
            options.flags[#options.flags + 1] = value
            if value == "--exact" then options.exact=true end
            index = index + 1
        elseif value:sub(1, 1) == "-" then
            return nil, "unknown option " .. value
        else
            positional[#positional + 1] = value
            index = index + 1
        end
    end
    return options, positional
end

function M.register(config, library_picker, preview)
    local command = {
        name="kew",
        aliases={"k"},
        description="Play and organize the local music library with Kew",
        category="Media",
        usage="atlas kew [command] [arguments]",
        details="A thin Atlas integration for the external Kew player. Kew owns playback, covers, visualizers, library navigation, search, and its terminal interface.",
        options={
            { name="--play", short="-p", value_name="path-or-query", description="Play a path, or search the library and choose tracks.", completion="path" },
            { name="--shuffle", short="-s", description="Shuffle the selected music." },
            { name="--exact", short="-e", description="Use literal rather than fuzzy library filtering." },
            { name="--no-cover", short="-c", description="Hide cover art for this session." },
            { name="--no-ui", short="-u", description="Play without the interactive interface." },
            { name="--quit-on-stop", short="-q", description="Exit when the current queue finishes." }
        },
        subcommands={
            { name="library", description="Open the local music library" },
            { name="play", description="Play paths", arguments={{name="<path...>", description="Audio files, albums, or folders.", completion="path"}} },
            { name="search", description="Search the library and select tracks to play", arguments={{name="<query>", description="Artist, album, or track."}} },
            { name="playlist", description="List, create, add to, or play M3U playlists" },
            { name="favorites", description="Play the Kew favorites playlist" },
            { name="path", description="Show or change the music library path", arguments={{name="[directory]", description="New library directory.", completion="directory"}} },
            { name="theme", description="Select a Kew theme", arguments={{name="<name>", description="Installed Kew theme."}} },
            { name="doctor", description="Check the Kew executable, library, and configuration" },
            { name="setup", description="Install or configure the optional Kew dependency" }
        },
        examples={
            { "atlas kew", "Open the Kew library." },
            { "atlas play \"~/Music/song.mp3\"", "Play one local file." },
            { "atlas play demo", "Choose matching tracks and start playing; legacy kew -p still works." },
            { "atlas kew search \"demo\"", "Search the local library with a themed picker." },
            { "atlas kew playlist create night *.mp3", "Create an M3U playlist." },
            { "atlas kew playlist play night", "Play a saved playlist." },
            { "atlas kew path \"D:/Music\"", "Move the library root used by Kew." },
            { "atlas kew doctor", "Inspect the optional dependency." }
        },
        run=function(arguments)
            if arguments[1] == "__preview" then
                preview.render(arguments[2] or "", arguments[3], arguments[4], arguments[5], arguments[6])
                return 0
            end
            local settings, load_reason = config.load()
            if not settings then ui.error("Could not load Kew configuration", load_reason); return 1 end
            local options, positional = parse(arguments)
            if not options then ui.error("Invalid Kew options", positional); return 2 end
            local action = positional[1]

            if action == "doctor" then return doctor(config, settings) and 0 or 1 end
            if action == "setup" then
                local ok, reason = setup(config, settings)
                if not ok then ui.error("Kew setup failed", reason); return 1 end
                return 0
            end
            if action == "path" then
                if not positional[2] then
                    if ui.json() then ui.data(atlas.json_string(settings.library) .. "\n") else ui.path(settings.library) end
                    return 0
                end
                if #positional ~= 2 then ui.error("Usage: atlas kew path <directory>"); return 2 end
                local configured, reason = configure_library(config, settings, positional[2])
                if not configured then ui.error("Could not change Kew library", reason); return 1 end
                if ui.json() then ui.data(atlas.json_string(configured.library) .. "\n"); return 0 end
                ui.success("Kew library updated")
                ui.path(configured.library)
                return 0
            end
            if action == "playlist" then
                local result, detail = playlists(settings, positional)
                if result == "play" then positional, action = detail, "__play"
                elseif not result then ui.error("Playlist operation failed", detail); return 1
                else return 0 end
            end

            local player_arguments = {}
            for _, value in ipairs(options.passthrough) do player_arguments[#player_arguments + 1] = value end
            local query = action == "search" and table.concat(positional, " ", 2) or nil
            if options.play and not exists(options.play) then
                if options.play:find("[/\\]") or options.play:match("^%a:") then
                    ui.error("Audio path not found", options.play); return 1
                end
                query = options.play
            end
            if query then
                if query:match("^%s*$") then ui.error("A search query is required"); return 2 end
                local selected, select_reason = library_picker.choose(settings.library, query, options.exact, preview)
                if selected == false then return 0 end
                if not selected then ui.error("Could not select music", select_reason); return 1 end
                player_arguments[#player_arguments + 1] = "play"
                for _, path in ipairs(selected) do player_arguments[#player_arguments + 1] = path end
            elseif options.play then
                player_arguments[#player_arguments + 1] = "play"
                player_arguments[#player_arguments + 1] = options.play
            elseif action == nil or action == "library" then
            elseif action == "play" or action == "__play" then
                if action == "play" then
                    if #positional < 2 then ui.error("Usage: atlas kew play <paths...>"); return 2 end
                    table.remove(positional, 1)
                end
                for _, value in ipairs(positional) do player_arguments[#player_arguments + 1] = value end
                if action == "play" then table.insert(player_arguments, #options.passthrough + 1, "play") end
            elseif action == "favorites" then player_arguments[#player_arguments + 1] = "."
            elseif action == "all" or action == "albums" then player_arguments[#player_arguments + 1] = action
            elseif action == "theme" then
                if not positional[2] then ui.error("A theme name is required"); return 2 end
                player_arguments[#player_arguments + 1] = "theme"
                player_arguments[#player_arguments + 1] = positional[2]
            else
                for _, value in ipairs(positional) do player_arguments[#player_arguments + 1] = value end
            end

            local executable = find_executable(settings)
            if not executable then
                ui.error("Kew is not installed", "Run atlas kew setup. The player is optional and is only loaded when this command is used.")
                return 1
            end

            local library, library_reason = ensure_directory(settings.library)
            if not library then ui.error("Invalid Kew library", library_reason); return 1 end
            local synced, sync_reason = sync_library(executable, library)
            if not synced then ui.error("Could not configure Kew library", sync_reason); return 1 end

            local result, reason = run(executable, player_arguments, true)
            if not result then ui.error("Kew failed", reason); return 1 end
            return 0
        end
    }
    atlas.command(command)
    local playback_options = {}
    for _,option in ipairs(command.options) do
        if option.name ~= "--play" then playback_options[#playback_options + 1]=option end
    end
    atlas.command({
        name="play",
        description="Choose and play local music",
        category="Media",
        usage="atlas play [query-or-path] [options]",
        details="A name filters the local library; a file path plays directly. With no arguments, opens Kew. Pipes print matching paths without playback.",
        arguments={{name="[query-or-path]", description="Song, artist, folder, or local audio file.", completion="path"}},
        options=playback_options,
        examples={
            {"atlas play demo", "Choose local demo tracks."},
            {'atlas play "D:/Music/song.mp3"', "Play a file directly."},
            {"atlas play demo -s", "Shuffle the selected tracks."}
        },
        run=function(arguments)
            local options,positional=parse(arguments)
            if not options then ui.error("Invalid playback options",positional); return 2 end
            if options.play then ui.error("Use atlas play <query-or-path>, without -p"); return 2 end
            local forwarded=options.flags
            if #positional > 0 then
                forwarded[#forwarded + 1]="--play"
                forwarded[#forwarded + 1]=table.concat(positional," ")
            end
            return command.run(forwarded)
        end
    })
end

return M
