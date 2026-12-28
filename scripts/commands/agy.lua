local function resolve_agy()
    local path, reason = atlas.which("agy")
    if path then return path end
    local local_app = atlas.getenv("LOCALAPPDATA")
    if local_app then
        path = local_app .. "/agy/bin/agy.exe"
        if atlas.fs.exists(path) and not atlas.fs.is_dir(path) then return path end
    end
    return nil, reason
end

atlas.command({
    name = "agy",
    description = "Launch the Antigravity CLI in this terminal",
    category = "Development",
    usage = "atlas agy [-- <agy-args...>]",
    details = "Use -- to pass options such as --help and --version directly to agy.",
    examples = {
        { "atlas agy", "Start Antigravity." },
        { "atlas agy -- --help", "Show the installed CLI help." }
    },
    run = function(args)
        local executable, reason = resolve_agy()
        if not executable then
            atlas.ui.error("Antigravity CLI was not found", reason)
            return 1
        end
        local result, failure = atlas.exec(executable, args, {
            spinner = false, capture_stdout = false, capture_stderr = false
        })
        if not result then atlas.ui.error("Could not launch agy", failure); return 1 end
        return result.exit_code
    end
})
