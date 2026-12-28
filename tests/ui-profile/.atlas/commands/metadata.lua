atlas.command({
    name = "metadata",
    description = "Unicode ação 東京 with structured help",
    category = "Development",
    aliases = { "meta" },
    usage = "atlas metadata [value]",
    examples = { "atlas metadata hello" },
    run = function(args)
        assert(type(atlas.ui.success) == "function", "config replaced the UI API")
        atlas.ui.heading("Shared UI", args[1] or "ready")
        atlas.ui.success("Metadata command finished")
        atlas.ui.table({"Name", "Path"}, {
            {"ação.txt", {value="D:/Projetos/東京 com espaço/ação.txt", style="path"}}
        })
        return 0
    end
})

atlas.command("activity", function()
    local result, reason = atlas.exec(atlas.getenv("ATLAS_ES"), {"--sleep", "5000"})
    if not result then atlas.ui.error(reason); return 1 end
    atlas.ui.success("Activity finished")
end, {description="A controlled slow subprocess for console tests", category="Tests"})
