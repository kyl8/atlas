# Lua

Atlas embeds Lua 5.4 through sol2. Lua handles configuration, user commands, plugins, themes, and completion providers. C++ still owns process execution, filesystem access, Windows integration, and command dispatch.

## Loading

Atlas reads `%USERPROFILE%/.atlas/config.lua` when configuration is needed. It then loads `.lua` files from `.atlas/commands` and `.atlas/plugins` when a command, help page, or home screen needs them. Files are executed with protected calls; a bad script becomes an Atlas error instead of a crash. `atlas --version` stays on the fast C++ path.

## Tools and output

`atlas.which("ffmpeg")` returns an executable path or `nil, reason`. It checks `atlas.tools`, PATH, then `atlas.tools_dir` or the default `~/.atlas/tools`. Ambiguous matches in the tools directory require an explicit path. `atlas.executable` gives the path of the running Atlas binary, which is useful for picker previews. `atlas.json_string(value)` quotes and escapes a string for JSON output.

## Commands

Register metadata so help and completion know how to describe the command:

```lua
atlas.command({
    name = "hello",
    description = "Say hello",
    category = "Personal",
    usage = "atlas hello [name]",
    aliases = { "hi" },
    arguments = { { name = "name" } },
    run = function(args)
        atlas.ui.success("Hello " .. (args[1] or "there"))
    end
})
```

The short form also works:

```lua
atlas.command("hello", function(args)
    atlas.ui.info("Hello " .. (args[1] or "there"))
end)
```

Handlers receive a one-based positional argument table. Metadata can include `description`, `category`, `usage`, `aliases`, `arguments`, `options`, `examples`, `details`, and `subcommands`.

## Core API

Lua calls the same implementations used by C++:

```lua
local result = atlas.exec("git", { "status", "--short" })
atlas.spawn("code", { "D:/Dev/Waluna" })
atlas.open("D:/Dev/Waluna")

local user = atlas.getenv("USERNAME")
atlas.setenv("ATLAS_MODE", "dev")
```

`atlas.exec` returns `exit_code`, `stdout`, and `stderr`. `atlas.spawn` accepts `hidden`, `new_console`, and `cwd` settings. `atlas.fs` provides `cwd`, `cd`, `exists`, `files`, `glob`, `read`, `write`, `write_atomic`, `resolve`, `is_dir`, and `mkdir`.

Process output can be consumed while the process is running. Callbacks are protected and run serially on the Lua state thread:

```lua
local result, err = atlas.exec("tool", { "--progress" }, {
    spinner = false,
    collect_stdout = false,
    on_stdout = function(chunk)
        -- Chunks are streamed as they arrive and may contain partial lines.
    end
})
```

The options table also accepts `on_stderr`, `collect`, `collect_stderr`, `capture_stdout`, `capture_stderr`, `stdin`, `cwd`, `hidden`, and a custom spinner string. Omitting it preserves the original `atlas.exec(executable, arguments)` behavior.

Use `atlas.ui` for output instead of ANSI escape sequences:

```lua
atlas.ui.heading("Release", "building Atlas")
atlas.ui.info("Preparing files")
atlas.ui.success("Done")
atlas.ui.warning("Destination already exists")
atlas.ui.error("Build failed")
atlas.ui.path("D:/Dev/Atlas")

local progress = atlas.ui.progress("Downloading")
progress:set_total(100)
progress:set_current(42)
progress:finish("Downloaded")
```

For streamed transfers, update everything in one frame:

```lua
progress:update({
    current = 1048576, total = 8388608, speed = 524288,
    eta = 14, estimated = false, label = "Audio"
})
atlas.ui.list({
    { "Output", "MP3" },
    { "File", { value = "D:/Music/song.mp3", style = "path" } }
})
```

Progress uses bytes, bytes/second, and ETA in seconds. Estimated totals are marked with `~`; narrow terminals compact the bar and its details. `atlas.ui.format_size(bytes)` and `atlas.ui.format_duration(milliseconds)` provide shared formatting. Use `atlas.ui.monotonic_ms()` for elapsed time, not wall-clock timestamps.

Use the optional fzf-backed picker for explicit interactive choices. It returns the original item values, so labels and descriptions stay presentation-only:

```lua
local selected, err = atlas.ui.pick({
    { value = "1", label = "First track", description = "3:42" },
    { value = "2", label = "Second track", description = "4:10" }
}, {
    multi = true,
    prompt = "Tracks > ",
    expect = { "left", "right" },
    border = "rounded",
    preview = {
        command = "atlas my-command preview {1}",
        window = "right,45%,border-left",
        label = " preview "
    }
})

if selected.key == "right" then
    -- Load the next page.
end
```

`atlas.ui.image(path, options)` renders an image through the same Sixel/TrueColor fallback used by Atlas art. Options include `width`, `height`, `max_width`, `max_height`, and `backend` (`auto`, `sixel`, or `blocks`). `atlas.sleep(milliseconds)` is available for small UI delays such as a dwell preview.

`atlas.ui.capabilities()` reports the current terminal's `is_tty`, `unicode`, `sixel`, `width`, `height`, `cell_width`, and `cell_height`. A picker preview can pass the parent's Sixel support and cell dimensions to its child process. Explicit `backend = "sixel"` with `--color always` also encodes images to redirected stdout, for a preview consumer that supports the protocol. Automatic mode remains terminal-only. `cell_width`, `cell_height`, and `pixel_scale` control the image's pixel footprint when rendering for such a consumer.

Picker `height` is a percentage of terminal height; `height_lines` uses a fixed number of lines instead. Set the latter for compact menus whose size follows the content. `min_height` (default 8) sets the minimum for percentage-height menus, within the terminal's available height. Disable `adaptive_height` when previews need more space than the result count would reserve.

Percentage-height pickers adapt their height to the result count by default (`adaptive_height = true`). Use relative margins such as `margin = "1,4%"` and preview sizes such as `window = "up,40%,border-bottom"` for live resizing. Picker previews are refreshed on resize, preserving the query and marked items. A manually specified `height_lines` or absolute margin remains an explicit fixed-size choice.

`border_label` names a picker; `footer` shows its keyboard hints. These use the active theme, like the rest of the picker.

`page_navigation = true` binds left/right to fzf's native page movement. Pass the entire result list to keep filtering and multi-selection global, and use `initial_index` to choose the initial cursor position. Image options `center = true` and `viewport_width` center the image in a cell-sized viewport; native output uses transparent Sixel padding, so the image stays centered inside a preview consumer.

Tables, spinners, sections, muted text, JSON output, and plain output are available through the same `atlas.ui` table. The active theme decides the appearance.

## Completion providers

Providers should be cheap and side-effect free:

```lua
atlas.completion.register("profiles", function()
    return { "debug", "release" }
end)
```

Reference one from argument metadata with `completion = "profiles"`. A provider may return strings or records with `value`, `description`, `kind`, and `score`.

## Home screen

Customize the home screen in `config.lua`:

```lua
atlas.ui.tagline = "A small tool for daily work"
atlas.ui.identity = {
    name = "atlas",
    separator = "  ·  ",
    version = false,
    palette = true
}
atlas.ui.home = {
    actions_title = "Start here",
    show_default_actions = true,
    facts = {
        { label = "User", value = atlas.getenv("USERNAME") or "unknown" }
    },
    actions = {
        { command = "atlas search <query>", description = "Find a file" }
    }
}
```

Set `atlas.ui.tagline = false` to hide the subtitle. Values are validated and adapted to the terminal width.
