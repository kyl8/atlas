#include "atlas/cli/parser.hpp"
#include "atlas/cli/registry.hpp"
#include "atlas/cli/options.hpp"
#include "atlas/completion.hpp"
#include "atlas/fuzzy.hpp"
#include "atlas/lua/runtime.hpp"
#include "atlas/platform/paths.hpp"
#include "atlas/platform/process.hpp"
#include "atlas/platform/service.hpp"
#include "atlas/platform/utf.hpp"
#include "atlas/tools.hpp"
#include "atlas/terminal/formatter.hpp"
#include "atlas/terminal/theme.hpp"
#include "atlas/terminal/ui.hpp"

#include <Windows.h>

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <chrono>
#include <iostream>
#include <stop_token>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace {

int failures = 0;

void check(const bool condition, const std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        ++failures;
    }
}

std::string lua_quote(const std::string& value) {
    std::string result = "\"";
    for (const char character : value) {
        if (character == '\\' || character == '\"') result.push_back('\\');
        result.push_back(character);
    }
    result.push_back('\"');
    return result;
}

void parser_tests() {
    const std::string_view input[]{"--debug", "search", "visual studio", "-n", "20"};
    auto parsed = atlas::cli::parse(input);
    check(parsed.has_value(), "parser accepts command arguments and flags");
    if (parsed) {
        check(parsed->debug && parsed->verbose, "debug implies verbose");
        check(parsed->command == "search", "parser reads command");
        check(parsed->arguments.size() == 3 && parsed->arguments[0] == "visual studio", "parser preserves quoted argument");
        check(parsed->arguments[1] == "-n" && parsed->arguments[2] == "20", "parser leaves command options untouched");
    }
    const std::string_view bad[]{"--wat"};
    check(!atlas::cli::parse(bad), "parser rejects unknown global option");
    const std::string_view output_flags[]{"search", "query", "--json", "--color=never"};
    auto flags = atlas::cli::parse(output_flags);
    check(flags && flags->json && flags->color == atlas::cli::ColorPreference::never && flags->arguments.size() == 1,
          "global output flags work after the command");
    const std::string_view conflicting[]{"--plain", "--json", "search", "query"};
    check(!atlas::cli::parse(conflicting), "parser rejects conflicting output modes");
    const std::string_view grouped[]{"-qv", "search", "query"};
    auto grouped_flags = atlas::cli::parse(grouped);
    check(grouped_flags && grouped_flags->quiet && grouped_flags->verbose &&
          grouped_flags->arguments.size() == 1, "global short flags can be grouped before the command");
    const std::string_view local_short[]{"kew", "-p", "song.mp3"};
    auto local = atlas::cli::parse(local_short);
    check(local && !local->plain && local->arguments == std::vector<std::string>({"-p", "song.mp3"}),
          "short options after the command belong to the command scope");
    const std::string_view attached_color[]{"-cnever", "search", "query"};
    auto color = atlas::cli::parse(attached_color);
    check(color && color->color == atlas::cli::ColorPreference::never,
          "global short option accepts an attached value");
    for (const auto name : {"-h", "-?", "--help"}) {
        const std::string_view help[]{name};
        const auto invocation = atlas::cli::parse(help);
        check(invocation && invocation->help, "standard and legacy global help flags work");
    }
    const std::string_view literal_arguments[]{"custom", "--", "-h", "--help"};
    const auto literal = atlas::cli::parse(literal_arguments);
    check(literal && !literal->help && literal->arguments == std::vector<std::string>({"--", "-h", "--help"}),
          "global parser preserves the command option boundary");
}

void completion_tests() {
    atlas::cli::Registry registry;
    auto handler = [](atlas::cli::CommandContext&, std::span<const std::string>) -> atlas::Result<int> { return 0; };
    atlas::cli::Command project{"project", "Open a registered project", "atlas project", {"p"}, handler};
    project.help.arguments = {{"<name>", "Project name", "projects"}};
    project.help.options = {{"-g, --go", "Open a shell"}};
    project.help.subcommands = {{"add", "Register a project", {}, {{"<path>", "Directory", "directory"}}}};
    check(registry.add(std::move(project)).has_value(), "completion fixture registers");
    check(registry.add({"projects", "List projects", "atlas projects", {}, handler}).has_value(),
          "second completion fixture registers");
    const auto provider = [](const std::string_view name, std::string_view,
                             std::span<const std::string>) -> atlas::Result<std::vector<atlas::completion::Item>> {
        if (name == "projects") return std::vector<atlas::completion::Item>{{"waluna", "D:\\Dev\\Waluna", atlas::completion::Kind::project}};
        return std::vector<atlas::completion::Item>{};
    };
    auto root = atlas::completion::complete(registry, {"atlas pro"}, provider);
    check(root && root->size() == 2 && (*root)[0].value == "project" && (*root)[1].value == "projects",
          "root completion is registry-driven and ranked");
    auto values = atlas::completion::complete(registry, {"atlas project w"}, provider);
    check(values && !values->empty() && values->front().value == "waluna", "dynamic argument provider completes context");
    auto flags = atlas::completion::complete(registry, {"atlas project --"}, provider);
    check(flags && std::ranges::any_of(*flags, [](const auto& item) { return item.value == "--go"; }),
          "command options come from shared metadata");
    auto global = atlas::completion::complete(registry, {"atlas --color a"}, provider);
    check(global && global->size() == 2 && global->front().value == "auto", "global option values complete before command");
    auto child = atlas::completion::complete(registry, {"atlas project a"}, provider);
    check(child && std::ranges::any_of(*child, [](const auto& item) { return item.value == "add"; }),
          "subcommands and dynamic arguments share one engine");
    auto middle = atlas::completion::complete(registry, {"atlas pro"}, provider);
    check(middle && !middle->empty(), "partial command lines do not require a complete parser invocation");
    auto fuzzy = atlas::completion::complete(registry, {"atlas prjt"}, provider);
    check(fuzzy && !fuzzy->empty() && fuzzy->front().value == "project",
          "completion uses the shared fuzzy scorer for non-contiguous input");
    atlas::cli::Command automatic{"custom", "Custom", "atlas custom", {}, handler};
    automatic.help.options = {{"--force", "Force operation"}, {"--mode <value>", "Select mode"}};
    atlas::cli::Registry automatic_registry;
    check(automatic_registry.add(std::move(automatic)).has_value(), "automatic option fixture registers");
    const auto* custom = automatic_registry.find("custom");
    check(custom && custom->help.options[0].label.starts_with("-f, ") &&
          custom->help.options[1].label.starts_with("-m, "), "registry assigns collision-free short options");
    const std::vector<std::string> compact{"-fmrelease"};
    const auto normalized = atlas::cli::normalize_options(*custom, compact);
    check(normalized == std::vector<std::string>({"--force", "--mode", "release"}),
          "central option parser expands grouped flags and attached values");
    const std::vector<std::string> literal_value{"-m", "-fmrelease"};
    check(atlas::cli::normalize_options(*custom, literal_value) ==
          std::vector<std::string>({"--mode", "-fmrelease"}), "option values are not expanded as flags");
    const std::vector<std::string> grouped_value{"-fm", "-force"};
    check(atlas::cli::normalize_options(*custom, grouped_value) ==
          std::vector<std::string>({"--force", "--mode", "-force"}), "grouped value option consumes its next value literally");
    const std::vector<std::string> help_flag{"-h"};
    check(atlas::cli::normalize_options(*custom, help_flag) == std::vector<std::string>({"--help"}),
          "unclaimed -h requests command help");
    const std::vector<std::string> literal_help{"--", "-h"};
    check(atlas::cli::normalize_options(*custom, literal_help) == literal_help, "help respects the option terminator");
    atlas::cli::Command local_help{"local", "Local", "atlas local", {}, handler};
    local_help.help.options = {{"-h, --here", "Legacy local scope"}};
    check(atlas::cli::normalize_options(local_help, help_flag) == std::vector<std::string>({"--here"}),
          "existing explicit local -h remains compatible");

    atlas::cli::Command legacy{"legacy", "Legacy", "atlas legacy", {}, handler};
    legacy.help.options = {{"-path <directory>", "External-style multi-character option"}};
    check(automatic_registry.add(std::move(legacy)).has_value(), "legacy option fixture registers");
    const auto* legacy_command = automatic_registry.find("legacy");
    const auto legacy_specs = atlas::cli::option_specs(legacy_command->help.options, false);
    check(legacy_specs.size() == 1 && legacy_specs.front().names.size() == 2 &&
          legacy_specs.front().canonical == "-path", "multi-character options receive a short alias without changing canonical form");
    const std::vector<std::string> legacy_short{legacy_specs.front().names.front(), "src"};
    check(atlas::cli::normalize_options(*legacy_command, legacy_short) ==
          std::vector<std::string>({"-path", "src"}), "legacy short alias normalizes to its original option");

    atlas::cli::Command option_case{"case", "Case", "atlas case", {}, handler};
    option_case.help.options = {{"-d, --depth <levels>", "Depth"}, {"-D, --dirs", "Directories"}};
    atlas::cli::Registry case_registry;
    check(case_registry.add(std::move(option_case)).has_value(), "case-sensitive option fixture registers");
    const auto case_options = atlas::completion::complete(case_registry, {"atlas case -"});
    check(case_options &&
          std::ranges::any_of(*case_options, [](const auto& item) { return item.value == "-d"; }) &&
          std::ranges::any_of(*case_options, [](const auto& item) { return item.value == "-D"; }),
          "completion preserves distinct upper- and lowercase short options");

    atlas::cli::Command scoped_short{"scoped", "Scoped", "atlas scoped", {}, handler};
    scoped_short.help.options = {{"-p, --play", "Uses a command-local short option"}};
    check(automatic_registry.add(std::move(scoped_short)).has_value(),
          "registry allows command short options that overlap global shortcuts");

    atlas::cli::Command conflicting_child{"nested", "Nested", "atlas nested", {}, handler};
    conflicting_child.help.options = {{"-f, --force", "Force operation"}};
    conflicting_child.help.subcommands = {{"run", "Run", {}, {}, {{"-f, --fast", "Run fast"}}}};
    check(!automatic_registry.add(std::move(conflicting_child)),
          "registry rejects ambiguous parent and subcommand short options");
}

void fuzzy_tests() {
    const auto exact = atlas::fuzzy::score("atlas", "atlas");
    const auto prefix = atlas::fuzzy::score("atlas", "atlas-project");
    const auto scattered = atlas::fuzzy::score("atlas", "axxtxxlxxaxxs");
    check(exact && prefix && scattered && *exact > *prefix && *prefix > *scattered,
          "fuzzy scoring prefers exact, compact matches");
    check(atlas::fuzzy::score("wlna", "Waluna").has_value(),
          "fuzzy scoring accepts missing characters case-insensitively");
    check(!atlas::fuzzy::score("atlas", "table"), "fuzzy scoring rejects out-of-order input");
    check(atlas::fuzzy::subsequence_regex("a+b.cpp") == "a.*\\+.*b.*\\..*c.*p.*p",
          "fuzzy candidate regex escapes metacharacters");
    check(atlas::fuzzy::edit_distance("serach", "search") == 2,
          "edit distance remains available for transposed command typos");
}

void formatter_tests() {
    using namespace atlas::terminal;
    check(format_filesize(18'429'124) == "17.6 MB", "filesize is human-readable");
    check(format_duration(std::chrono::milliseconds(318)) == "318 ms", "short duration uses milliseconds");
    check(format_duration(std::chrono::milliseconds(14'382)) == "14.4 s", "long duration uses seconds");
    check(format_number(1'284'932) == "1,284,932", "number uses grouping");
    check(display_width("ação") == 4, "UTF-8 width counts codepoints, not bytes");
    check(display_width("東京") == 4, "wide Unicode uses two terminal cells");
    check(display_width(ellipsize("D:/very/long/path", 8)) <= 8, "ellipsize respects terminal width");
    check(sanitize_text("\x1b[31mred\x1b[0m\x1b]0;title\a") == "red",
          "semantic text strips terminal control sequences");
    for (const auto& line : wrap_text("ação 東京 words words words\nsecond line", 12))
        check(display_width(line) <= 12, "wrapped Unicode text fits its cell budget");
    check(truncate_path("D:/very/long/path/main.cpp", 20).ends_with("/main.cpp"),
          "path truncation preserves the basename when possible");
    check(format_relative_time(1000, 1120) == "2 min ago", "relative timestamps are centralized");
}

void theme_tests() {
    const auto root = std::filesystem::temp_directory_path() /
        (L"atlas-theme-tests-" + std::to_wstring(GetCurrentProcessId()));
    std::error_code error;
    std::filesystem::create_directories(root, error);
    const auto file = root / L"custom.lua";
    {
        std::ofstream output(file, std::ios::binary);
        output << "return { styles = { accent = { fg = '#123456', bold = true }, success = { fg = 'banana' } } }";
    }
    auto loaded = atlas::terminal::load_theme_file(file, atlas::terminal::default_theme());
    check(loaded.has_value(), "declarative Lua theme loads without standard libraries");
    if (loaded) {
        const auto accent = loaded->theme[atlas::terminal::StyleToken::accent];
        check(accent.foreground == atlas::terminal::Rgb{0x12, 0x34, 0x56} && accent.bold,
              "theme overrides semantic styles");
        const auto primary = loaded->theme[atlas::terminal::StyleToken::primary];
        const auto default_primary = atlas::terminal::default_theme()[atlas::terminal::StyleToken::primary];
        check(primary.foreground == default_primary.foreground && primary.bold == default_primary.bold,
              "incomplete themes retain compiled defaults");
        check(!loaded->warnings.empty(), "invalid colors fall back with a warning");
    }
    const auto unsafe_file = root / L"unsafe.lua";
    {
        std::ofstream output(unsafe_file, std::ios::binary);
        output << "return { styles = {}, probe = os.execute }";
    }
    check(!atlas::terminal::load_theme_file(unsafe_file, atlas::terminal::default_theme()),
          "theme loader does not expose os or other standard libraries");
    const auto looping_file = root / L"loop.lua";
    {
        std::ofstream output(looping_file, std::ios::binary);
        output << "while true do end";
    }
    auto limited = atlas::terminal::load_theme_file(looping_file, atlas::terminal::default_theme());
    check(!limited && limited.error().detail.find("instruction limit") != std::string::npos,
          "theme loader interrupts non-declarative infinite work");
    check(!atlas::terminal::find_theme_file("atlas-theme-definitely-missing-98431"),
          "missing themes return a recoverable error");
    const auto palette_file = root / L"palette.lua";
    {
        std::ofstream output(palette_file);
        output << "return { name='Named', author='Test', palette={rose='#ABCDEF'}, "
                  "styles={accent={fg='rose'}, path={fg='rose'}, progress_fill={fg='rose'}}, "
                  "art={type='ascii', inline={'Atlas'}, width=900} }";
    }
    const auto palette = atlas::terminal::load_theme_file(palette_file, atlas::terminal::default_theme());
    check(palette && palette->warnings.empty() && palette->theme.palette.size() == 1,
          "named palette loads and compiles once");
    if (palette) {
        using enum atlas::terminal::StyleToken;
        check(palette->theme[heading].foreground == atlas::terminal::Rgb{0xAB, 0xCD, 0xEF},
              "new semantic headings inherit existing theme accents");
        check(palette->theme[directory].foreground == palette->theme[path].foreground,
              "directory inherits path style");
        check(palette->theme[progress_filled].foreground == palette->theme[accent].foreground,
              "progress_fill alias resolves to the shared token");
        check(palette->theme.art.width == 64 && palette->theme.art.lines[0] == "Atlas",
              "declarative inline art is bounded");
    }
    const auto auto_art_file = root / L"auto-art.lua";
    {
        std::ofstream output(auto_art_file);
        output << "return { art={type='image', size='auto', backend='blocks'} }";
    }
    const auto auto_art = atlas::terminal::load_theme_file(auto_art_file, atlas::terminal::default_theme());
    check(auto_art && auto_art->theme.art.automatic_size && !auto_art->theme.art.width_configured &&
          !auto_art->theme.art.height_configured &&
          auto_art->theme.art.backend == atlas::terminal::ImageBackend::blocks,
          "automatic image sizing and backend are declarative");
    const auto manual_art_file = root / L"manual-art.lua";
    {
        std::ofstream output(manual_art_file);
        output << "return { art={type='image', size='auto', width=36, height=12} }";
    }
    const auto manual_art = atlas::terminal::load_theme_file(manual_art_file, atlas::terminal::default_theme());
    check(manual_art && !manual_art->theme.art.automatic_size && manual_art->theme.art.width == 36 &&
          manual_art->theme.art.height == 12 && manual_art->theme.art.width_configured &&
          manual_art->theme.art.height_configured, "manual image dimensions override automatic sizing");
    std::filesystem::remove_all(root, error);
}

void registry_tests() {
    atlas::cli::Registry registry;
    auto added = registry.add({"search", "Search", "atlas search", {"find"},
        [](atlas::cli::CommandContext&, std::span<const std::string>) -> atlas::Result<int> { return 7; }});
    check(added.has_value(), "registry adds a command");
    check(registry.find("search") != nullptr && registry.find("find") != nullptr, "registry resolves name and alias");
    check(!registry.add({"find", "Duplicate", "", {}, [](atlas::cli::CommandContext&, std::span<const std::string>) -> atlas::Result<int> { return 0; }}),
          "registry rejects duplicate aliases");
    const auto suggestions = registry.suggestions("serach");
    check(!suggestions.empty() && suggestions.front() == "search", "registry suggests mistyped commands");
}

void utf_and_path_tests() {
    constexpr std::string_view original = "ação 東京 🚀";
    auto wide = atlas::win::widen(original);
    check(wide.has_value(), "UTF-8 converts to UTF-16");
    if (wide) {
        auto roundtrip = atlas::win::narrow(*wide);
        check(roundtrip && *roundtrip == original, "Unicode conversion round-trips");
    }
    const std::string invalid("\xC3\x28", 2);
    check(!atlas::win::widen(invalid), "invalid UTF-8 is rejected");
    auto home = atlas::win::resolve_path("~/.atlas/path with spaces");
    check(home && home->is_absolute() && home->filename() == L"path with spaces", "tilde and spaced paths resolve");
}

void quoting_tests() {
    using atlas::win::quote_argument;
    check(quote_argument(L"plain") == L"plain", "plain argument is unchanged");
    check(quote_argument(L"") == L"\"\"", "empty argument is quoted");
    check(quote_argument(L"two words") == L"\"two words\"", "spaced argument is quoted");
    check(quote_argument(L"say\"hi") == L"\"say\\\"hi\"", "embedded quote is escaped");
    check(quote_argument(L"C:\\path with space\\") == L"\"C:\\path with space\\\\\"", "trailing slash is doubled before quote");
}

void process_tests(const std::filesystem::path& helper) {
    const std::vector<std::wstring> arguments{L"plain", L"two words", L"say\"hi", L"ação 東京", L"ends\\"};
    std::string observed_stdout;
    std::string observed_stderr;
    atlas::win::ProcessOptions observed_options;
    observed_options.on_stdout = [&](const std::string_view chunk) { observed_stdout.append(chunk); };
    observed_options.on_stderr = [&](const std::string_view chunk) { observed_stderr.append(chunk); };
    auto result = atlas::win::execute(helper.native(), arguments, observed_options);
    check(result.has_value(), "process starts from an explicit path with spaces support");
    if (result) {
        auto output = atlas::win::widen(result->stdout_text);
        check(output && output->find(L"two words") != std::wstring::npos, "process preserves spaces");
        check(output && output->find(L"say\"hi") != std::wstring::npos, "process preserves quotes");
        check(output && output->find(L"ação 東京") != std::wstring::npos, "process preserves Unicode");
        check(output && output->find(L"ends\\") != std::wstring::npos, "process preserves trailing slashes");
        check(result->stderr_text.find("helper-stderr") != std::string::npos, "stderr is captured independently");
        check(observed_stdout == result->stdout_text && observed_stderr == result->stderr_text,
              "process callbacks receive chunks for progress adapters");
    }
    const std::vector<std::wstring> exit_arguments{L"--exit", L"37"};
    auto exited = atlas::win::execute(helper.native(), exit_arguments);
    check(exited && exited->exit_code == 37, "process exit code is preserved");
    auto spawned = atlas::win::spawn(helper.native(), exit_arguments, true);
    check(spawned && *spawned != 0, "detached hidden process returns a PID");

    std::stop_source cancellation;
    std::jthread canceller([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
        cancellation.request_stop();
    });
    atlas::win::ProcessOptions options;
    options.stop_token = cancellation.get_token();
    const std::vector<std::wstring> sleep_arguments{L"--sleep", L"5000"};
    auto cancelled = atlas::win::execute(helper.native(), sleep_arguments, options);
    check(!cancelled && cancelled.error().message == "Process was cancelled", "process observes cancellation");
    check(!atlas::win::execute(L"atlas-definitely-missing-executable-98431.exe", {}), "missing executable is reported");
}

void service_tests() {
    const auto absent = atlas::win::query_service(L"Atlas-Test-Service-That-Does-Not-Exist");
    check(absent && !absent->installed && !absent->running && !absent->automatic,
          "missing Windows services are reported as not installed");
}

void tool_locator_tests(const std::filesystem::path& helper) {
    const auto root = std::filesystem::temp_directory_path() /
        (L"atlas-tool-tests-" + std::to_wstring(GetCurrentProcessId()));
    const auto nested = root / L"everything";
    std::error_code error;
    std::filesystem::create_directories(nested, error);
    const auto nested_tool = nested / L"es.exe";
    std::filesystem::copy_file(helper, nested_tool, std::filesystem::copy_options::overwrite_existing, error);
    check(!error, "tool fixture is created in a nested directory");

    atlas::ToolLocationOptions options;
    options.tools_directory = root;
    auto found = atlas::locate_tool("es", options);
    check(found && std::filesystem::equivalent(*found, nested_tool, error), "tool locator checks one package-directory level");

    const auto direct_tool = root / L"es.exe";
    std::filesystem::copy_file(helper, direct_tool, std::filesystem::copy_options::overwrite_existing, error);
    auto ambiguous = atlas::locate_tool("es", options);
    check(!ambiguous && ambiguous.error().kind == atlas::ErrorKind::usage, "tool locator rejects ambiguous matches");

    options.configured_path = nested_tool;
    auto explicit_tool = atlas::locate_tool("es", options);
    check(explicit_tool && std::filesystem::equivalent(*explicit_tool, nested_tool, error), "explicit tool path has precedence");

    const auto resolved_root = std::filesystem::weakly_canonical(root, error);
    const auto resolved_temp = std::filesystem::weakly_canonical(std::filesystem::temp_directory_path(), error);
    if (!error && resolved_root.parent_path() == resolved_temp && resolved_root.filename().native().starts_with(L"atlas-tool-tests-")) {
        std::filesystem::remove_all(resolved_root, error);
    }
}

void lua_tests(const std::filesystem::path& helper) {
    const auto temporary = std::filesystem::temp_directory_path() /
        (L"atlas-tests-" + std::to_wstring(GetCurrentProcessId()) + L"-ação space");
    std::error_code error;
    std::filesystem::create_directories(temporary, error);
    check(!error, "Unicode temporary directory is created");
    const auto script = temporary / L"command test.lua";
    const auto output = temporary / L"result.txt";
    auto helper_utf8 = atlas::win::narrow(helper.native()).value_or("");
    auto output_utf8 = atlas::win::narrow(output.native()).value_or("");
    {
        std::ofstream file(script, std::ios::binary);
        file << "atlas.tools = { es = 'configured-es.exe' }\n"
                "atlas.theme = 'custom'\n"
                "atlas.theme_overrides = { accent = { fg = '#010203' } }\n"
                "atlas.command('hello', function(args)\n"
                "  local result, err = atlas.exec(" << lua_quote(helper_utf8) << ", {args[1], 'two words'})\n"
                "  if not result then error(err) end\n"
                "  atlas.fs.write(" << lua_quote(output_utf8) << ", result.stdout)\n"
                "  return result.exit_code\n"
                "end)\n"
                "atlas.command('libraries', function()\n"
                "  local enabled = type(string) == 'table' and type(table) == 'table' and type(math) == 'table'\n"
                "    and type(package) == 'table' and type(io) == 'table' and type(os) == 'table' and type(utf8) == 'table'\n"
                "  return enabled and type(debug) == 'nil' and 0 or 91\n"
                "end)\n"
                "atlas.command('api-check', function()\n"
                "  local contents, err = atlas.fs.read(" << lua_quote(output_utf8) << ")\n"
                "  if not contents then error(err) end\n"
                "  local found = atlas.fs.exists(" << lua_quote(output_utf8) << ")\n"
                "  local surface = type(atlas.open) == 'function' and type(atlas.spawn) == 'function'\n"
                "    and type(atlas.fs.files) == 'function' and type(atlas.ui.success) == 'function'\n"
                "  return found and surface and string.find(contents, 'two words', 1, true) and 0 or 92\n"
                "end)\n"
                "atlas.command('spawn-check', function()\n"
                "  local pid, err = atlas.spawn(" << lua_quote(helper_utf8) << ", {'--exit', '0'}, true)\n"
                "  if not pid then error(err) end\n"
                "  return pid > 0 and 0 or 93\n"
                "end)\n"
                "atlas.command('boom', function()\n"
                "  local missing = nil\n"
                "  return missing.value\n"
                "end)\n"
                "atlas.command('reserved', function() return 1 end)\n";
    }

    atlas::lua::Runtime runtime;
    check(runtime.valid(), "Lua runtime initializes");
    auto loaded = runtime.load_file(script);
    check(loaded.has_value(), "Lua loads from a Unicode path with spaces");
    check(runtime.has_command("hello"), "Lua command registers");
    const std::vector<std::string> arguments{"ação"};
    auto invoked = runtime.invoke("hello", arguments);
    check(invoked && *invoked == 0, "Lua command executes and returns exit code");
    check(runtime.invoke("libraries", {}) == 0, "Lua runtime opens expected libraries and leaves debug disabled");
    check(runtime.invoke("api-check", {}) == 0, "atlas.fs namespace and Atlas API bindings are available");
    check(runtime.invoke("spawn-check", {}) == 0, "atlas.spawn reuses the central process runner");
    auto command_error = runtime.invoke("boom", {});
    check(!command_error && command_error.error().detail.find("command test.lua") != std::string::npos &&
          command_error.error().detail.find("boom") != std::string::npos,
          "protected Lua command errors preserve plugin and command context");
    check(!runtime.invoke("missing-command", {}), "invoking a missing Lua command returns an error");
    atlas::cli::Registry lua_registry;
    check(lua_registry.add({"reserved", "C++ command", "atlas reserved", {},
        [](atlas::cli::CommandContext&, std::span<const std::string>) -> atlas::Result<int> { return 77; }}).has_value(),
        "C++ command fixture registers before Lua commands");
    check(runtime.add_commands_to(lua_registry).has_value() && lua_registry.find("hello") != nullptr,
          "Lua commands join the main command registry");
    atlas::terminal::Ui plain_ui({.mode = atlas::terminal::OutputMode::plain, .quiet = true});
    atlas::cli::CommandContext context{plain_ui};
    check(lua_registry.find("reserved")->handler(context, {}) == 77,
          "C++ commands retain precedence over colliding Lua commands");
    auto configured = runtime.configured_tool("es");
    check(configured && *configured == "configured-es.exe", "Lua configuration is readable");
    auto configured_theme = runtime.configured_theme();
    check(configured_theme && *configured_theme == "custom", "Lua theme selection is readable");
    auto theme = atlas::terminal::default_theme();
    std::vector<std::string> warnings;
    runtime.apply_theme_overrides(theme, warnings);
    check(theme[atlas::terminal::StyleToken::accent].foreground == atlas::terminal::Rgb{1, 2, 3},
          "Lua theme overrides merge into semantic theme");
    std::ifstream result_file(output, std::ios::binary);
    const std::string contents(std::istreambuf_iterator<char>(result_file), {});
    check(contents.find("two words") != std::string::npos, "Lua process API and file API work together");
    result_file.close();

    const auto syntax_script = temporary / L"syntax error.lua";
    const auto runtime_script = temporary / L"runtime error.lua";
    const auto duplicate_script = temporary / L"duplicate.lua";
    {
        std::ofstream file(syntax_script, std::ios::binary);
        file << "atlas.command('broken', function(\n";
    }
    {
        std::ofstream file(runtime_script, std::ios::binary);
        file << "error('runtime explode')\n";
    }
    {
        std::ofstream file(duplicate_script, std::ios::binary);
        file << "atlas.command('hello', function() return 0 end)\n";
    }
    auto syntax_error = runtime.load_file(syntax_script);
    check(!syntax_error && syntax_error.error().detail.find("syntax error.lua") != std::string::npos,
          "Lua syntax errors are protected and include the source file");
    auto script_error = runtime.load_file(runtime_script);
    check(!script_error && script_error.error().detail.find("runtime explode") != std::string::npos,
          "Lua top-level runtime errors do not crash Atlas");
    check(!runtime.load_file(duplicate_script), "duplicate Lua command registration is protected");
    check(!runtime.load_file(temporary / L"missing.lua"), "missing Lua files return an I/O error");
    check(runtime.invoke("hello", arguments) == 0, "Lua state remains usable after protected errors");

    const auto resolved_temp = std::filesystem::weakly_canonical(temporary, error);
    const auto resolved_root = std::filesystem::weakly_canonical(std::filesystem::temp_directory_path(), error);
    if (!error && resolved_temp.parent_path() == resolved_root && resolved_temp.filename().native().starts_with(L"atlas-tests-")) {
        std::filesystem::remove_all(resolved_temp, error);
    }
}

} // namespace

int wmain(const int argc, wchar_t* argv[]) {
    if (argc != 2) {
        std::cerr << "Usage: atlas_tests <process-helper>\n";
        return 2;
    }
    parser_tests();
    completion_tests();
    fuzzy_tests();
    formatter_tests();
    theme_tests();
    registry_tests();
    utf_and_path_tests();
    quoting_tests();
    process_tests(argv[1]);
    service_tests();
    tool_locator_tests(argv[1]);
    lua_tests(argv[1]);
    if (failures == 0) std::cout << "All Atlas tests passed\n";
    return failures == 0 ? 0 : 1;
}
