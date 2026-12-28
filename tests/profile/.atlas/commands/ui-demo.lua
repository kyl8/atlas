atlas.command("ui-demo", function()
    atlas.ui.heading("Lua UI", "shared renderer")
    atlas.ui.info("Rendering a semantic table")
    atlas.ui.table(
        { "NAME", "VALUE" },
        {
            {
                { value = "Atlas", style = "accent" },
                { value = "42", style = "number" }
            }
        }
    )
    local spinner = atlas.ui.spinner("Lua spinner")
    spinner:finish()
    local progress = atlas.ui.progress("Lua progress")
    progress:set_total(100)
    progress:set_current(50)
    progress:set_speed(1024)
    progress:finish()
    atlas.ui.success("Lua UI complete")
end)
