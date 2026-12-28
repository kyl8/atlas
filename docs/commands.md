# Commands

Atlas keeps command metadata in one registry. Help, aliases, options, and completion use the same source for C++ and Lua commands.

## PowerShell installation

Run this command in Windows PowerShell 5.1 or PowerShell 7 on Windows x64:

```powershell
irm https://raw.githubusercontent.com/kyl8/atlas/main/install.ps1 | iex
```

The installer checks the release ZIP against its SHA-256, installs under `%LOCALAPPDATA%\Programs\Atlas`, adds the bin directory to your user PATH and enables Tab completion and `atlas cd` in both user profiles. Run it again to update. Existing projects, plugins and config stay in `~/.atlas`. Use `atlas completion uninstall powershell` to remove the managed profile integration. PowerShell must allow local profile scripts.

Run `atlas doctor` for the executable, PowerShell integration, configuration, theme, Lua errors, image backend and Everything status. `atlas doctor --json` exits with 1 for configuration or extension errors. Everything is optional. Install Everything and put its ES CLI in `~/.atlas/tools` or on PATH for indexed search. Configure image art with `backend = "auto"` to use Sixel in Windows Terminal 1.22+ and the fallback renderer elsewhere.

## Conventions

Atlas follows [CLI Guidelines](https://clig.dev/): explicit commands, useful defaults, readable help, predictable pipes, and compatible changes. Short aliases are registered explicitly, never guessed from prefixes. `s`, `o`, `t`, `r`, and `c` mean `search`, `open`, `theme`, `run`, and `completion`. Existing names and flags remain valid.

```powershell
atlas s example -f -n 20
atlas o .
atlas t set monokai
atlas r cleanup.lua
atlas -h
```

`-h` and `--help` show help. A compatibility exception is `search -h`, which still means `--here`; use `search --help` for help. Explicit command-local shortcuts retain their meaning. Options taking values consume those values literally, and `--` ends option parsing.

Lua commands can use the same registry aliases and grouped short flags; no shell-specific dispatch is needed. Plugins can expose a direct primary action, such as `atlas play <query>`, while keeping management subcommands explicit. Personal plugins are not bundled with Atlas.

## Search

`atlas search <query>` searches indexed files and folders with Everything. Literal names receive Atlas fuzzy ranking; expressions such as `*.cpp` and `ext:lua` keep Everything's native behavior.

```powershell
atlas search example
atlas search "*.cpp" --files -n 20
atlas search example --here
atlas search example --here --tree
atlas search main --exact
atlas search main --pick
```

`--pick` opens an interactive list. Move with arrows or Page Up/Down, press Enter to open or Esc to cancel.

`--here` restricts the search to the current directory. With no query, it browses that directory. Use `--tree`, `--files`, `--dirs`, `--limit`, `--depth`, `--all`, `--path`, and `--sort` to refine results. `--status` reports the Everything service and index. `find` is an alias for `search`.

## Files

`atlas ls [path]` lists one directory with mode, date, size, and name. `atlas tree [path]` recursively explores a bounded tree. `atlas open <path-or-url>` delegates to the Windows Shell.

`atlas recent` lists up to 30 local files and folders opened successfully by Atlas. Use `atlas recent 1` to reopen the newest, `atlas recent --pick` to choose one or `atlas recent --clear` to erase the list. URLs are excluded. Set `$env:ATLAS_NO_HISTORY = '1'` to disable recording.

## Tools, themes, and scripts

`atlas setup <directory>` creates the user folders and records the external tools directory without overwriting `config.lua`. `atlas tools` lists configured tools and resolved paths; `atlas tool <name>` inspects one tool.

`atlas theme` lists themes, `atlas theme set <name>` selects one, and `atlas theme preview [name]` previews it. `atlas completion powershell|bash|zsh|fish` prints a shell adapter. `atlas run <file.lua>` executes one Lua script in a fresh runtime.

The bundled project script includes `atlas cd <project>`. Dot-source `share/atlas/shell/atlas.ps1` from your installation to change the current PowerShell directory. Without that wrapper, the command prints the saved path. The wrapper also supports the original `project <name> -gs` syntax.

## Bundled Lua scripts

The PowerShell installer adds missing commands and plugins to `~/.atlas`. It preserves existing scripts, plugin folders and disabled entry points. The release ZIP also contains the original scripts in `share/atlas`. External tools are separate installations.

| Command | What it does |
| --- | --- |
| `atlas dl doctor` | Check yt-dlp, FFmpeg, ffprobe and optional tools. |
| `atlas ytdl search "example" --json` | Search without downloading. Use `--provider soundcloud` or `--provider all` to change providers. |
| `atlas dl <url> --here` | Save authorized media in the current folder. Use `--single`, `--items 1,3` or `--all` to control playlists. |
| `atlas download config` | Show the current preset. Use `atlas dl config set search.limit 10` to save a preference. |
| `atlas kew doctor` | Check the local library and the optional Kew player. |
| `atlas kew path <directory>` | Select a local library. |
| `atlas play "example" --json` | List matching files without starting the player. Interactive selection uses fzf. |
| `atlas kew playlist create demo "*.mp3"` | Create an M3U8 playlist without replacing an existing one. |
| `atlas agy -- --help` | Forward arguments to an installed Antigravity CLI with its normal permission prompts. |

Put executables on PATH or in `~/.atlas/tools`. To resolve multiple installations, initialize `atlas.tools = atlas.tools or {}` in `config.lua` and set the path, for example `atlas.tools.ffmpeg = "C:/Tools/ffmpeg.exe"`. The installer does not install players or download media. `atlas kew setup` explicitly requests Kew installation through winget.

Plugin preferences, recent search results and cover previews stay under `~/.atlas/plugins`. Keep INI files, caches and your project database private when sharing scripts.

## Output

Interactive terminals get the themed renderer. Redirected output stays predictable: data goes to `stdout`, progress and diagnostics to `stderr`. Use `--plain`, `--json`, or `--raw` for scripts and pipes. Long global options work anywhere; global short options belong before the command, so command-local shortcuts stay independent. Command short options can be grouped, such as `-hf` for `--here --files`.
