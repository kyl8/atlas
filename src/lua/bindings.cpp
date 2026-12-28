#include "atlas/lua/runtime.hpp"
#include "atlas/lua/errors.hpp"

#include "atlas/platform/paths.hpp"
#include "atlas/platform/process.hpp"
#include "atlas/platform/shell.hpp"
#include "atlas/platform/utf.hpp"
#include "atlas/terminal/image.hpp"
#include "atlas/terminal/formatter.hpp"
#include "atlas/terminal/theme.hpp"
#include "atlas/terminal/ui.hpp"
#include "atlas/tools.hpp"

#include <Windows.h>

#include <algorithm>
#include <charconv>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <tuple>
#include <utility>
#include <vector>

namespace atlas::lua {
namespace {

using LuaResult = std::tuple<sol::object, sol::object>;

std::string error_text(const Error& error) {
    if (error.detail.empty()) return error.message;
    return error.message + ": " + error.detail;
}

template <typename Value>
LuaResult lua_success(const sol::state_view lua, Value&& value) {
    return {sol::make_object(lua, std::forward<Value>(value)), sol::make_object(lua, sol::nil)};
}

LuaResult lua_failure(const sol::state_view lua, const Error& error) {
    return {sol::make_object(lua, sol::nil), sol::make_object(lua, error_text(error))};
}

Result<std::vector<std::wstring>> process_arguments(const sol::optional<sol::table>& source) {
    std::vector<std::wstring> arguments;
    if (!source) return arguments;
    arguments.reserve(source->size());
    for (std::size_t index = 1; index <= source->size(); ++index) {
        const sol::object item = (*source)[index];
        if (!item.is<std::string>()) {
            return std::unexpected(Error{ErrorKind::lua, "Every process argument must be a string"});
        }
        auto wide = win::widen(item.as<std::string>());
        if (!wide) return std::unexpected(wide.error());
        arguments.push_back(std::move(*wide));
    }
    return arguments;
}

Result<std::filesystem::path> lua_path(const std::string_view path) {
    return win::resolve_path(path);
}

struct LuaExecOptions {
    win::ProcessOptions process;
    std::optional<sol::protected_function> stdout_callback;
    std::optional<sol::protected_function> stderr_callback;
    bool spinner{true};
    std::string spinner_label;
};

Result<LuaExecOptions> lua_exec_options(const sol::optional<sol::table>& source,
                                        const std::string_view executable) {
    LuaExecOptions result;
    result.spinner_label = "Running " + std::string(executable);
    if (!source) return result;
    const auto table = *source;
    result.process.hidden = table.get_or("hidden", false);
    result.process.capture_stdout = table.get_or("capture_stdout", result.process.capture_stdout);
    result.process.capture_stderr = table.get_or("capture_stderr", result.process.capture_stderr);
    if (const sol::optional<bool> collect = table["collect"]) {
        result.process.collect_stdout = *collect;
        result.process.collect_stderr = *collect;
    }
    result.process.collect_stdout = table.get_or("collect_stdout", result.process.collect_stdout);
    result.process.collect_stderr = table.get_or("collect_stderr", result.process.collect_stderr);

    const sol::object input = table["stdin"];
    if (input != sol::nil) {
        if (!input.is<std::string>()) {
            return std::unexpected(Error{ErrorKind::usage, "atlas.exec stdin must be a string"});
        }
        result.process.stdin_text = input.as<std::string>();
    }

    const sol::object cwd = table["cwd"];
    if (cwd != sol::nil) {
        if (!cwd.is<std::string>()) {
            return std::unexpected(Error{ErrorKind::usage, "atlas.exec cwd must be a string"});
        }
        auto path = lua_path(cwd.as<std::string>());
        if (!path) return std::unexpected(path.error());
        result.process.working_directory = std::move(*path);
    }

    const sol::object spinner = table["spinner"];
    if (spinner != sol::nil) {
        if (spinner.is<bool>()) result.spinner = spinner.as<bool>();
        else if (spinner.is<std::string>()) result.spinner_label = spinner.as<std::string>();
        else return std::unexpected(Error{ErrorKind::usage, "atlas.exec spinner must be a boolean or string"});
    }

    const auto callback = [&](const char* name, std::optional<sol::protected_function>& target) -> Status {
        const sol::object value = table[name];
        if (value == sol::nil) return {};
        if (!value.is<sol::protected_function>()) {
            return std::unexpected(Error{ErrorKind::usage,
                std::string("atlas.exec ") + name + " must be a function"});
        }
        target = value.as<sol::protected_function>();
        return {};
    };
    if (auto status = callback("on_stdout", result.stdout_callback); !status) return std::unexpected(status.error());
    if (auto status = callback("on_stderr", result.stderr_callback); !status) return std::unexpected(status.error());
    return result;
}

Error callback_error(const std::string_view stream, const std::string_view raw) {
    const auto parsed = parse_error(raw);
    return Error{ErrorKind::lua, "Lua " + std::string(stream) + " callback failed", parsed.message};
}

Result<std::string> path_utf8(const std::filesystem::path& path) {
    return win::narrow(path.native());
}

struct PickerItem {
    std::string value;
    std::string label;
    std::string description;
};

std::string picker_text(std::string value) {
    std::ranges::replace_if(value, [](const char character) {
        return character == '\r' || character == '\n' || character == '\t';
    }, ' ');
    return value;
}

Result<std::vector<PickerItem>> picker_items(const sol::table& source) {
    std::vector<PickerItem> items;
    items.reserve(source.size());
    for (std::size_t index = 1; index <= source.size(); ++index) {
        const sol::object value = source[index];
        PickerItem item;
        if (value.is<std::string>()) {
            item.value = value.as<std::string>();
            item.label = item.value;
        } else if (value.is<sol::table>()) {
            const auto table = value.as<sol::table>();
            item.value = table.get_or("value", table.get_or(1, std::string{}));
            item.label = table.get_or("label", item.value);
            item.description = table.get_or("description", std::string{});
        } else {
            return std::unexpected(Error{ErrorKind::usage,
                "atlas.ui.pick items must be strings or tables"});
        }
        if (item.value.empty()) {
            return std::unexpected(Error{ErrorKind::usage,
                "atlas.ui.pick item values cannot be empty"});
        }
        item.label = picker_text(std::move(item.label));
        item.description = picker_text(std::move(item.description));
        items.push_back(std::move(item));
    }
    return items;
}

std::string color_hex(const terminal::Rgb color) {
    constexpr char digits[] = "0123456789ABCDEF";
    std::string value{"#000000"};
    const auto write = [&](const std::size_t offset, const std::uint8_t byte) {
        value[offset] = digits[byte >> 4];
        value[offset + 1] = digits[byte & 0x0f];
    };
    write(1, color.red);
    write(3, color.green);
    write(5, color.blue);
    return value;
}

void add_picker_color(std::vector<std::string>& values, const std::string_view name,
                      const terminal::TextStyle& style) {
    if (style.foreground) values.push_back(std::string(name) + ':' + color_hex(*style.foreground));
}

void add_picker_background(std::vector<std::string>& values, const std::string_view name,
                           const terminal::TextStyle& style) {
    if (style.background) values.push_back(std::string(name) + ':' + color_hex(*style.background));
}

Result<std::filesystem::path> lua_tool(Runtime& runtime, const std::string_view name) {
    ToolLocationOptions options;
    if (auto configured = runtime.configured_tool(name)) {
        auto path = lua_path(*configured);
        if (!path) return std::unexpected(path.error());
        options.configured_path = std::move(*path);
    }
    if (auto directory = runtime.configured_tools_directory()) {
        auto path = lua_path(*directory);
        if (path) options.tools_directory = std::move(*path);
    } else if (auto home = win::user_atlas_directory()) {
        options.tools_directory = *home / L"tools";
    }
    return locate_tool(name, options);
}

terminal::Ui& require_ui(terminal::Ui* ui) {
    if (ui == nullptr) throw std::runtime_error("Atlas UI is not available");
    return *ui;
}

cli::HelpEntry help_entry(const sol::object& source) {
    if (source.is<std::string>()) return {source.as<std::string>(), {}};
    if (!source.is<sol::table>()) throw std::runtime_error("command metadata entry must be a string or table");
    const auto table = source.as<sol::table>();
    cli::HelpEntry result;
    result.label = table.get_or("name", table.get_or(1, std::string{}));
    const auto short_name = table.get_or("short", std::string{});
    if (!short_name.empty()) result.label = short_name + ", " + result.label;
    const auto value_name = table.get_or("value_name", std::string{});
    if (!value_name.empty()) result.label += " <" + value_name + ">";
    result.description = table.get_or("description", table.get_or(2, std::string{}));
    sol::object completion = table["completion"];
    if (completion == sol::nil) completion = table["values"];
    if (completion.is<std::string>()) result.completion = completion.as<std::string>();
    else if (completion.is<sol::table>()) {
        const auto values = completion.as<sol::table>();
        for (std::size_t index = 1; index <= values.size(); ++index) {
            const sol::object value = values[index];
            if (value.is<std::string>()) result.values.emplace_back(value.as<std::string>(), std::string{});
            else if (value.is<sol::table>()) {
                const auto item = value.as<sol::table>();
                result.values.emplace_back(item.get_or("value", item.get_or(1, std::string{})),
                                           item.get_or("description", item.get_or(2, std::string{})));
            }
        }
    }
    return result;
}

void help_entries(const sol::table& metadata, const char* key, std::vector<cli::HelpEntry>& target) {
    const sol::optional<sol::table> values = metadata[key];
    if (!values) return;
    for (std::size_t index = 1; index <= values->size(); ++index) target.push_back(help_entry((*values)[index]));
}

std::string cell_text(const sol::object& value) {
    if (value == sol::nil) return {};
    if (!value.is<std::string>()) throw std::runtime_error("Table cell values must be strings or numbers");
    return value.as<std::string>();
}

terminal::Table ui_table(const sol::table& headers, const sol::table& rows) {
    terminal::Table table;
    const auto column_count = headers.size();
    table.columns.reserve(column_count);
    for (std::size_t column = 1; column <= column_count; ++column) {
        const sol::object heading = headers[column];
        if (!heading.is<std::string>()) throw std::runtime_error("Table headers must be strings");
        table.columns.emplace_back(heading.as<std::string>());
    }
    table.rows.reserve(rows.size());
    for (std::size_t row_index = 1; row_index <= rows.size(); ++row_index) {
        const sol::object source_row = rows[row_index];
        if (!source_row.is<sol::table>()) throw std::runtime_error("Every table row must be a table");
        const sol::table row_table = source_row.as<sol::table>();
        std::vector<terminal::TableCell> row;
        row.reserve(column_count);
        for (std::size_t column = 1; column <= column_count; ++column) {
            const sol::object source_cell = row_table[column];
            terminal::TableCell cell;
            if (source_cell.is<sol::table>()) {
                const sol::table styled = source_cell.as<sol::table>();
                cell.text = cell_text(styled["value"]);
                const sol::optional<std::string> style = styled["style"];
                if (style) cell.style = terminal::style_token(*style);
            } else {
                cell.text = cell_text(source_cell);
            }
            row.push_back(std::move(cell));
        }
        table.rows.push_back(std::move(row));
    }
    return table;
}

struct SpinnerHandle {
    std::unique_ptr<terminal::Spinner> value;
    explicit SpinnerHandle(std::unique_ptr<terminal::Spinner> spinner) : value(std::move(spinner)) {}
    SpinnerHandle(const SpinnerHandle&) = delete;
    SpinnerHandle& operator=(const SpinnerHandle&) = delete;
    SpinnerHandle(SpinnerHandle&&) noexcept = default;
    SpinnerHandle& operator=(SpinnerHandle&&) noexcept = default;

    void finish(const sol::optional<std::string>& message) {
        if (value) value->finish(message.value_or(""));
    }
};

struct ProgressHandle {
    std::unique_ptr<terminal::Progress> value;
    explicit ProgressHandle(std::unique_ptr<terminal::Progress> progress) : value(std::move(progress)) {}
    ProgressHandle(const ProgressHandle&) = delete;
    ProgressHandle& operator=(const ProgressHandle&) = delete;
    ProgressHandle(ProgressHandle&&) noexcept = default;
    ProgressHandle& operator=(ProgressHandle&&) noexcept = default;

    void set_total(const std::uint64_t total) const { if (value) value->set_total(total); }
    void set_current(const std::uint64_t current) const { if (value) value->set_current(current); }
    void set_speed(const double speed) const { if (value) value->set_speed(speed); }
    void update(const sol::table& snapshot) const {
        if (!value) return;
        const auto current = snapshot.get_or("current", std::uint64_t{});
        const auto total = snapshot.get_or("total", std::uint64_t{});
        const auto eta = snapshot.get<sol::optional<double>>("eta");
        value->update(current, total, snapshot.get_or("speed", 0.0),
            snapshot.get_or("label", std::string{"Downloading"}), snapshot.get_or("estimated", false),
            eta ? std::optional<double>{*eta} : std::nullopt);
    }
    void finish(const sol::optional<std::string>& message) {
        if (value) value->finish(message.value_or(""));
    }
};

} // namespace

void Runtime::register_api() {
    auto atlas = state_->create_named_table("atlas");
    const auto add_command = [this](std::string name, sol::protected_function handler,
                                   const sol::optional<sol::table>& metadata) {
        cli::CommandHelp help;
        std::string description;
        std::string usage;
        if (metadata) {
            description = metadata->get_or("description", std::string{});
            usage = metadata->get_or("usage", std::string{});
            help.details = metadata->get_or("details", std::string{});
            if (help.details.empty()) help.details = metadata->get_or("long_description", std::string{});
            help.category = metadata->get_or("category", std::string("User commands"));
            help_entries(*metadata, "arguments", help.arguments);
            help_entries(*metadata, "options", help.options);
            help_entries(*metadata, "examples", help.examples);
            const sol::optional<sol::table> subcommands = (*metadata)["subcommands"];
            if (subcommands) for (std::size_t index = 1; index <= subcommands->size(); ++index) {
                const auto item = subcommands->get<sol::table>(index);
                cli::SubcommandHelp child;
                child.name = item.get<std::string>("name");
                child.description = item.get_or("description", std::string{});
                const sol::optional<sol::table> aliases = item["aliases"];
                if (aliases) for (std::size_t alias = 1; alias <= aliases->size(); ++alias)
                    child.aliases.push_back(aliases->get<std::string>(alias));
                help_entries(item, "arguments", child.arguments);
                help_entries(item, "options", child.options);
                help.subcommands.push_back(std::move(child));
            }
        }
        register_command(name, std::move(handler));
        auto& command = commands_.at(name);
        command.description = std::move(description);
        command.usage = std::move(usage);
        command.help = std::move(help);
        if (metadata) {
            const sol::optional<sol::table> aliases = (*metadata)["aliases"];
            if (aliases) for (std::size_t i = 1; i <= aliases->size(); ++i)
                command.aliases.push_back(aliases->get<std::string>(i));
        }
    };
    atlas.set_function("command", sol::overload(
        [add_command](std::string name, sol::protected_function handler) {
            add_command(std::move(name), std::move(handler), sol::nullopt);
        }, add_command,
        [add_command](const sol::table& metadata) {
            const sol::object handler = metadata["run"];
            if (!handler.is<sol::protected_function>()) throw std::runtime_error("atlas.command requires a run function");
            add_command(metadata.get<std::string>("name"), handler.as<sol::protected_function>(), metadata);
        }));

    auto completion_api = state_->create_table();
    atlas["completion"] = completion_api;
    completion_api.set_function("register", [this](std::string name, sol::protected_function handler) {
        register_completion_provider(std::move(name), std::move(handler));
    });

    if (auto executable = win::executable_path()) {
        if (auto path = path_utf8(*executable)) atlas["executable"] = *path;
    }
    atlas.set_function("which", [this](const std::string& name, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_tool(*this, name);
        if (!path) return lua_failure(lua, path.error());
        auto value = path_utf8(*path);
        if (!value) return lua_failure(lua, value.error());
        return lua_success(lua, std::move(*value));
    });
    atlas.set_function("json_string", [](const std::string& value) {
        return "\"" + terminal::json_escape(value) + "\"";
    });

    atlas.set_function("exec", [this](const std::string& executable,
                                      const sol::optional<sol::table>& source_arguments,
                                      const sol::optional<sol::table>& source_options,
                                      sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto wide_executable = win::widen(executable);
        if (!wide_executable) return lua_failure(lua, wide_executable.error());
        auto arguments = process_arguments(source_arguments);
        if (!arguments) return lua_failure(lua, arguments.error());
        auto options = lua_exec_options(source_options, executable);
        if (!options) return lua_failure(lua, options.error());
        std::optional<Error> stream_error;
        const auto bind_callback = [&](const std::optional<sol::protected_function>& source,
                                       const std::string_view stream) -> std::function<void(std::string_view)> {
            if (!source) return {};
            return [handler = *source, &stream_error, stream](const std::string_view chunk) mutable {
                if (stream_error) return;
                auto invocation = handler(std::string(chunk));
                if (invocation.valid()) return;
                const sol::error error = invocation;
                stream_error = callback_error(stream, error.what());
                throw std::runtime_error(stream_error->message);
            };
        };
        options->process.on_stdout = bind_callback(options->stdout_callback, "stdout");
        options->process.on_stderr = bind_callback(options->stderr_callback, "stderr");
        auto activity = ui_ && options->spinner ? ui_->spinner(options->spinner_label) : nullptr;
        auto result = win::execute(*wide_executable, *arguments, options->process);
        if (activity) activity->finish();
        if (stream_error) return lua_failure(lua, *stream_error);
        if (!result) return lua_failure(lua, result.error());
        auto output = lua.create_table_with(
            "exit_code", result->exit_code,
            "stdout", result->stdout_text,
            "stderr", result->stderr_text);
        return lua_success(lua, std::move(output));
    });

    atlas.set_function("spawn", [](const std::string& executable,
                                    const sol::optional<sol::table>& source_arguments,
                                    const sol::optional<sol::object>& source_options,
                                    sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto wide_executable = win::widen(executable);
        if (!wide_executable) return lua_failure(lua, wide_executable.error());
        auto arguments = process_arguments(source_arguments);
        if (!arguments) return lua_failure(lua, arguments.error());
        win::SpawnOptions options;
        if (source_options && *source_options != sol::nil) {
            if (source_options->is<bool>()) {
                options.hidden = source_options->as<bool>();
            } else if (source_options->is<sol::table>()) {
                const auto table = source_options->as<sol::table>();
                options.hidden = table.get_or("hidden", false);
                options.new_console = table.get_or("new_console", false);
                const sol::optional<std::string> cwd = table["cwd"];
                if (cwd) {
                    auto path = lua_path(*cwd);
                    if (!path) return lua_failure(lua, path.error());
                    options.working_directory = std::move(*path);
                }
            } else {
                return lua_failure(lua, Error{ErrorKind::usage, "Spawn options must be a boolean or table"});
            }
        }
        auto result = win::spawn(*wide_executable, *arguments, options);
        if (!result) return lua_failure(lua, result.error());
        return lua_success(lua, *result);
    });

    atlas.set_function("open", [](const std::string& target, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        Result<std::wstring> wide = win::widen(target);
        if (target.find("://") == std::string::npos) {
            auto path = win::resolve_path(target);
            if (!path) return lua_failure(lua, path.error());
            wide = path->native();
        }
        if (!wide) return lua_failure(lua, wide.error());
        auto opened = win::shell_open(*wide);
        if (!opened) return lua_failure(lua, opened.error());
        return lua_success(lua, true);
    });

    atlas.set_function("getenv", [](const std::string& name, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto wide_name = win::widen(name);
        if (!wide_name) return lua_failure(lua, wide_name.error());
        const auto required = GetEnvironmentVariableW(wide_name->c_str(), nullptr, 0);
        if (required == 0) return lua_success(lua, sol::nil);
        std::wstring value(required, L'\0');
        const auto written = GetEnvironmentVariableW(wide_name->c_str(), value.data(), required);
        if (written == 0 || written >= required) {
            return lua_failure(lua, Error{ErrorKind::windows, "Could not read environment variable"});
        }
        value.resize(written);
        auto utf8 = win::narrow(value);
        if (!utf8) return lua_failure(lua, utf8.error());
        return lua_success(lua, std::move(*utf8));
    });

    atlas.set_function("setenv", [](const std::string& name, const sol::optional<std::string>& value,
                                    sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto wide_name = win::widen(name);
        if (!wide_name) return lua_failure(lua, wide_name.error());
        std::optional<std::wstring> wide_value;
        if (value) {
            auto converted = win::widen(*value);
            if (!converted) return lua_failure(lua, converted.error());
            wide_value = std::move(*converted);
        }
        if (!SetEnvironmentVariableW(wide_name->c_str(), wide_value ? wide_value->c_str() : nullptr)) {
            const auto code = GetLastError();
            return lua_failure(lua, Error{ErrorKind::windows, "Could not set environment variable",
                                          win::error_message(code), code});
        }
        return lua_success(lua, true);
    });
    atlas.set_function("sleep", [](const int milliseconds) {
        std::this_thread::sleep_for(std::chrono::milliseconds(std::clamp(milliseconds, 0, 60'000)));
    });

    auto fs = state_->create_table();
    atlas["fs"] = fs;
    auto cwd = [](sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        std::error_code error;
        const auto path = std::filesystem::current_path(error);
        if (error) return lua_failure(lua, Error{ErrorKind::io, "Could not read current directory", error.message()});
        auto value = path_utf8(path);
        if (!value) return lua_failure(lua, value.error());
        return lua_success(lua, std::move(*value));
    };
    auto cd = [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        std::error_code error;
        std::filesystem::current_path(*path, error);
        if (error) return lua_failure(lua, Error{ErrorKind::io, "Could not change directory", error.message()});
        return lua_success(lua, true);
    };
    auto exists = [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        std::error_code error;
        const auto found = std::filesystem::exists(*path, error);
        if (error) return lua_failure(lua, Error{ErrorKind::io, "Could not inspect path", error.message()});
        return lua_success(lua, found);
    };
    auto files = [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto directory = lua_path(input);
        if (!directory) return lua_failure(lua, directory.error());
        auto output = lua.create_table();
        std::error_code error;
        std::size_t index = 1;
        for (std::filesystem::directory_iterator iterator(*directory, error), end;
             !error && iterator != end; iterator.increment(error)) {
            auto path = path_utf8(iterator->path());
            auto name = path_utf8(iterator->path().filename());
            auto extension = path_utf8(iterator->path().extension());
            if (!path || !name || !extension) {
                return lua_failure(lua, Error{ErrorKind::windows, "Could not encode a file path"});
            }
            output[index++] = lua.create_table_with(
                "path", std::move(*path), "name", std::move(*name),
                "extension", std::move(*extension), "is_directory", iterator->is_directory(error));
        }
        if (error) return lua_failure(lua, Error{ErrorKind::io, "Could not enumerate directory", error.message()});
        return lua_success(lua, std::move(output));
    };
    auto glob = [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto pattern = lua_path(input);
        if (!pattern) return lua_failure(lua, pattern.error());
        auto output = lua.create_table();
        WIN32_FIND_DATAW data{};
        const auto search = FindFirstFileW(pattern->c_str(), &data);
        if (search == INVALID_HANDLE_VALUE) {
            if (GetLastError() == ERROR_FILE_NOT_FOUND) return lua_success(lua, std::move(output));
            const auto code = GetLastError();
            return lua_failure(lua, Error{ErrorKind::windows, "Could not evaluate glob", win::error_message(code), code});
        }
        std::size_t index = 1;
        do {
            if (std::wstring_view(data.cFileName) == L"." || std::wstring_view(data.cFileName) == L"..") continue;
            auto value = path_utf8(pattern->parent_path() / data.cFileName);
            if (!value) {
                FindClose(search);
                return lua_failure(lua, value.error());
            }
            output[index++] = std::move(*value);
        } while (FindNextFileW(search, &data));
        const auto code = GetLastError();
        FindClose(search);
        if (code != ERROR_NO_MORE_FILES) {
            return lua_failure(lua, Error{ErrorKind::windows, "Could not evaluate glob", win::error_message(code), code});
        }
        return lua_success(lua, std::move(output));
    };
    auto read = [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        std::ifstream stream(*path, std::ios::binary);
        if (!stream) return lua_failure(lua, Error{ErrorKind::io, "Could not read file"});
        std::string contents(std::istreambuf_iterator<char>(stream), {});
        return lua_success(lua, std::move(contents));
    };
    auto write = [](const std::string& input, const std::string& contents,
                    sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        std::ofstream stream(*path, std::ios::binary | std::ios::trunc);
        stream.write(contents.data(), static_cast<std::streamsize>(contents.size()));
        if (!stream) return lua_failure(lua, Error{ErrorKind::io, "Could not write file"});
        return lua_success(lua, true);
    };

    fs.set_function("cwd", cwd);
    fs.set_function("cd", cd);
    fs.set_function("exists", exists);
    fs.set_function("files", files);
    fs.set_function("glob", glob);
    fs.set_function("read", read);
    fs.set_function("write", write);
    fs.set_function("resolve", [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        auto value = path_utf8(*path);
        if (!value) return lua_failure(lua, value.error());
        return lua_success(lua, *value);
    });
    fs.set_function("is_dir", [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        std::error_code error;
        const auto found = std::filesystem::is_directory(*path, error);
        if (error == std::errc::no_such_file_or_directory) error.clear();
        if (error) return lua_failure(lua, Error{ErrorKind::io, "Could not inspect directory", error.message()});
        return lua_success(lua, found);
    });
    fs.set_function("mkdir", [](const std::string& input, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        std::error_code error;
        std::filesystem::create_directories(*path, error);
        if (error) return lua_failure(lua, Error{ErrorKind::io, "Could not create directory", error.message()});
        return lua_success(lua, true);
    });
    fs.set_function("write_atomic", [](const std::string& input, const std::string& contents,
                                         const std::string& expected, sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(input);
        if (!path) return lua_failure(lua, path.error());
        auto saved = win::write_atomic(*path, contents, expected);
        if (!saved) return lua_failure(lua, saved.error());
        return lua_success(lua, true);
    });
    atlas.set_function("cwd", cwd);
    atlas.set_function("cd", cd);
    atlas.set_function("exists", exists);
    atlas.set_function("files", files);
    atlas.set_function("glob", glob);
    atlas.set_function("read", read);
    atlas.set_function("write", write);

    bind_ui();
}

void Runtime::bind_ui() {
    sol::table atlas = (*state_)["atlas"];
    ui_api_ = state_->create_table();
    auto ui = ui_api_;
    atlas["ui"] = ui;
    ui.set_function("human", [this]() { return require_ui(ui_).human(); });
    ui.set_function("json", [this]() { return require_ui(ui_).json(); });
    ui.set_function("interactive", [this]() { return require_ui(ui_).interactive(); });
    ui.set_function("capabilities", [this](sol::this_state state) {
        sol::state_view lua(state);
        const auto& caps = require_ui(ui_).capabilities();
        auto result = lua.create_table();
        result["is_tty"] = caps.is_tty;
        result["unicode"] = caps.unicode;
        result["sixel"] = caps.sixel;
        result["width"] = caps.width;
        result["height"] = caps.height;
        result["cell_width"] = caps.cell_width;
        result["cell_height"] = caps.cell_height;
        return result;
    });
    ui.set_function("data", [this](const std::string& text) { require_ui(ui_).data(text); });
    ui.new_usertype<SpinnerHandle>("Spinner", sol::no_constructor,
        "finish", &SpinnerHandle::finish);
    ui.new_usertype<ProgressHandle>("Progress", sol::no_constructor,
        "set_total", &ProgressHandle::set_total,
        "set_current", &ProgressHandle::set_current,
        "set_speed", &ProgressHandle::set_speed,
        "update", &ProgressHandle::update,
        "finish", &ProgressHandle::finish);
    ui.set_function("info", [this](const std::string& message) { require_ui(ui_).info(message); });
    ui.set_function("success", [this](const std::string& message) { require_ui(ui_).success(message); });
    ui.set_function("warning", [this](const std::string& message) { require_ui(ui_).warning(message); });
    ui.set_function("error", [this](const std::string& message, const sol::optional<std::string>& detail) {
        require_ui(ui_).error(message, detail.value_or(""));
    });
    ui.set_function("muted", [this](const std::string& message) { require_ui(ui_).muted(message); });
    ui.set_function("heading", [this](const std::string& title, const sol::optional<std::string>& subject) {
        require_ui(ui_).heading(title, subject.value_or(""));
    });
    ui.set_function("section", [this](const std::string& title, const sol::optional<std::string>& detail) {
        require_ui(ui_).section(title, detail.value_or(""));
    });
    ui.set_function("table", [this](const sol::table& headers, const sol::table& rows) {
        require_ui(ui_).table(ui_table(headers, rows));
    });
    ui.set_function("list", [this](const sol::table& rows) {
        sol::table headers = state_->create_table();
        std::size_t columns = 0;
        for (std::size_t index = 1; index <= rows.size(); ++index) {
            const sol::object row = rows[index];
            if (row.is<sol::table>()) columns = (std::max)(columns, row.as<sol::table>().size());
        }
        for (std::size_t column = 1; column <= columns; ++column) headers[column] = "";
        require_ui(ui_).list(ui_table(headers, rows).rows);
    });
    ui.set_function("format_size", [](const std::uint64_t bytes) { return terminal::format_filesize(bytes); });
    ui.set_function("format_duration", [](const double milliseconds) {
        const auto bounded = std::isfinite(milliseconds) ? std::clamp(milliseconds, 0.0, 1e12) : 0.0;
        return terminal::format_duration(std::chrono::duration_cast<std::chrono::nanoseconds>(
            std::chrono::duration<double, std::milli>(bounded)));
    });
    ui.set_function("monotonic_ms", [] {
        return std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now().time_since_epoch()).count();
    });
    ui.set_function("spinner", [this](const std::string& message) {
        return SpinnerHandle{require_ui(ui_).spinner(message)};
    });
    ui.set_function("progress", [this](const std::string& message) {
        return ProgressHandle{require_ui(ui_).progress(message)};
    });
    ui.set_function("image", [this](const std::string& source,
                                     const sol::optional<sol::table>& source_options,
                                     sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto path = lua_path(source);
        if (!path) return lua_failure(lua, path.error());

        terminal::ImageOptions options;
        if (source_options) {
            const auto positive = [&](const char* name, const std::size_t fallback) {
                return static_cast<std::size_t>(std::max(1, source_options->get_or(name,
                    static_cast<int>(fallback))));
            };
            options.max_width = positive("max_width", options.max_width);
            options.max_height = positive("max_height", options.max_height);
            const auto width = source_options->get_or("width", 0);
            const auto height = source_options->get_or("height", 0);
            if (width > 0) options.width = static_cast<std::size_t>(width);
            if (height > 0) options.height = static_cast<std::size_t>(height);
            const auto cell_width = source_options->get_or("cell_width", 0);
            const auto cell_height = source_options->get_or("cell_height", 0);
            if (cell_width > 0) options.cell_width = static_cast<std::size_t>(cell_width);
            if (cell_height > 0) options.cell_height = static_cast<std::size_t>(cell_height);
            options.pixel_scale = source_options->get_or("pixel_scale", options.pixel_scale);
            options.center = source_options->get_or("center", options.center);
            const auto viewport_width = source_options->get_or("viewport_width", 0);
            if (viewport_width > 0) options.viewport_width = static_cast<std::size_t>(viewport_width);
            const auto backend = source_options->get_or("backend", std::string{"auto"});
            if (backend == "auto") options.backend = terminal::ImageBackend::automatic;
            else if (backend == "sixel") options.backend = terminal::ImageBackend::sixel;
            else if (backend == "blocks") options.backend = terminal::ImageBackend::blocks;
            else return lua_failure(lua, Error{ErrorKind::usage,
                "atlas.ui.image backend must be auto, sixel, or blocks"});
        }

        auto rendered = terminal::render_image(require_ui(ui_), *path, options);
        if (!rendered) return lua_failure(lua, rendered.error());
        if (rendered->native()) {
            require_ui(ui_).data(rendered->sixel);
            require_ui(ui_).data("\n");
        } else {
            for (const auto& line : rendered->lines) require_ui(ui_).data_line(line);
        }
        auto result = lua.create_table();
        result["width"] = rendered->width;
        result["height"] = rendered->height;
        result["native"] = rendered->native();
        return lua_success(lua, std::move(result));
    });
    ui.set_function("pick", [this](const sol::table& source_items,
                                    const sol::optional<sol::table>& source_options,
                                    sol::this_state state) -> LuaResult {
        sol::state_view lua(state);
        auto& atlas_ui = require_ui(ui_);
        if (!atlas_ui.interactive()) {
            return lua_failure(lua, Error{ErrorKind::usage,
                "atlas.ui.pick requires an interactive terminal"});
        }
        auto items = picker_items(source_items);
        if (!items) return lua_failure(lua, items.error());
        auto executable = lua_tool(*this, "fzf");
        if (!executable) return lua_failure(lua, executable.error());

        bool multi = false;
        bool adaptive_height = true;
        bool page_navigation = false;
        int initial_index = 1;
        std::string prompt{"Select > "};
        std::string header;
        std::string query;
        std::string border;
        std::string margin;
        std::string padding;
        std::string list_label;
        std::string input_label;
        std::string header_label;
        std::string border_label;
        std::string footer;
        std::string preview_command;
        std::string preview_window;
        std::string preview_label;
        std::vector<std::string> expected_keys;
        int height = 70;
        int min_height = 8;
        int height_lines = 0;
        if (source_options) {
            multi = source_options->get_or("multi", multi);
            adaptive_height = source_options->get_or("adaptive_height", adaptive_height);
            page_navigation = source_options->get_or("page_navigation", page_navigation);
            initial_index = std::clamp(source_options->get_or("initial_index", initial_index), 1,
                                      static_cast<int>((std::max)(items->size(), std::size_t{1})));
            prompt = source_options->get_or("prompt", prompt);
            header = source_options->get_or("header", header);
            query = source_options->get_or("query", query);
            border = source_options->get_or("border", border);
            margin = source_options->get_or("margin", margin);
            padding = source_options->get_or("padding", padding);
            list_label = source_options->get_or("list_label", list_label);
            input_label = source_options->get_or("input_label", input_label);
            header_label = source_options->get_or("header_label", header_label);
            border_label = source_options->get_or("border_label", border_label);
            footer = source_options->get_or("footer", footer);
            height = std::clamp(source_options->get_or("height", height), 20, 100);
            min_height = std::clamp(source_options->get_or("min_height", min_height), 1, 200);
            height_lines = source_options->get_or("height_lines", height_lines);
            if (height_lines < 0 || height_lines > 200) {
                return lua_failure(lua, Error{ErrorKind::usage,
                    "atlas.ui.pick height_lines must be between 0 and 200"});
            }
            const sol::object preview = (*source_options)["preview"];
            if (preview.is<std::string>()) preview_command = preview.as<std::string>();
            else if (preview.is<sol::table>()) {
                const auto values = preview.as<sol::table>();
                preview_command = values.get_or("command", std::string{});
                preview_window = values.get_or("window", std::string{});
                preview_label = values.get_or("label", std::string{});
            } else if (preview != sol::nil) {
                return lua_failure(lua, Error{ErrorKind::usage,
                    "atlas.ui.pick preview must be a command string or table"});
            }
            if (preview_command.find_first_of("\r\n") != std::string::npos) {
                return lua_failure(lua, Error{ErrorKind::usage,
                    "atlas.ui.pick preview command cannot contain newlines"});
            }
            const sol::object expect = (*source_options)["expect"];
            if (expect != sol::nil) {
                if (!expect.is<sol::table>()) {
                    return lua_failure(lua, Error{ErrorKind::usage,
                        "atlas.ui.pick expect must be a table of key names"});
                }
                const auto keys = expect.as<sol::table>();
                expected_keys.reserve(keys.size());
                for (std::size_t index = 1; index <= keys.size(); ++index) {
                    const sol::object key = keys[index];
                    if (!key.is<std::string>()) {
                        return lua_failure(lua, Error{ErrorKind::usage,
                            "atlas.ui.pick expect entries must be strings"});
                    }
                    auto name = key.as<std::string>();
                    const auto valid = !name.empty() && std::ranges::all_of(name, [](const char value) {
                        return (value >= 'a' && value <= 'z') || (value >= 'A' && value <= 'Z')
                            || (value >= '0' && value <= '9') || value == '-';
                    });
                    if (!valid) {
                        return lua_failure(lua, Error{ErrorKind::usage,
                            "atlas.ui.pick expect contains an invalid key name"});
                    }
                    expected_keys.push_back(std::move(name));
                }
            }
        }

        std::string input;
        for (std::size_t index = 0; index < items->size(); ++index) {
            input += std::to_string(index);
            input.push_back('\t');
            input += (*items)[index].label;
            if (!(*items)[index].description.empty()) {
                input.push_back('\t');
                input += (*items)[index].description;
            }
            input.push_back('\n');
        }

        std::vector<std::string> arguments{
            "--delimiter=\t", "--with-nth=2..", "--layout=reverse",
            "--height=" + (height_lines > 0 ? std::to_string(height_lines)
                : (adaptive_height ? "~" : "") + std::to_string(height) + '%'),
            "--min-height=" + std::to_string(min_height), "--info=inline-right",
            "--prompt=" + picker_text(std::move(prompt)), "--pointer=>", "--marker=*",
            "--bind=ctrl-a:select-all,ctrl-d:deselect-all"};
        if (multi) arguments.emplace_back("--multi");
        if (page_navigation) arguments.emplace_back("--bind=left:page-up,right:page-down");
        if (initial_index > 1) {
            arguments.emplace_back("--bind=start:pos(" + std::to_string(initial_index) + ')');
        }
        if (!expected_keys.empty()) {
            std::string expect{"--expect="};
            for (std::size_t index = 0; index < expected_keys.size(); ++index) {
                if (index != 0) expect.push_back(',');
                expect += expected_keys[index];
            }
            arguments.push_back(std::move(expect));
        }
        if (!header.empty()) arguments.push_back("--header=" + picker_text(std::move(header)));
        if (!query.empty()) arguments.push_back("--query=" + picker_text(std::move(query)));
        if (!border.empty()) arguments.push_back("--border=" + picker_text(std::move(border)));
        if (!margin.empty()) arguments.push_back("--margin=" + picker_text(std::move(margin)));
        if (!padding.empty()) arguments.push_back("--padding=" + picker_text(std::move(padding)));
        if (!list_label.empty()) arguments.push_back("--list-label=" + picker_text(std::move(list_label)));
        if (!input_label.empty()) arguments.push_back("--input-label=" + picker_text(std::move(input_label)));
        if (!header_label.empty()) arguments.push_back("--header-label=" + picker_text(std::move(header_label)));
        if (!border_label.empty()) arguments.push_back("--border-label=" + picker_text(std::move(border_label)));
        if (!footer.empty()) arguments.push_back("--footer=" + picker_text(std::move(footer)));
        if (!preview_command.empty()) {
            arguments.push_back("--preview=" + preview_command);
            arguments.emplace_back("--bind=resize:refresh-preview");
            if (!preview_window.empty()) arguments.push_back("--preview-window=" + picker_text(std::move(preview_window)));
            if (!preview_label.empty()) arguments.push_back("--preview-label=" + picker_text(std::move(preview_label)));
        }
        if (atlas_ui.color()) {
            std::vector<std::string> colors;
            const auto& theme = atlas_ui.theme();
            add_picker_color(colors, "fg", theme[terminal::StyleToken::primary]);
            add_picker_color(colors, "fg+", theme[terminal::StyleToken::selection]);
            add_picker_color(colors, "hl", theme[terminal::StyleToken::highlight]);
            add_picker_color(colors, "hl+", theme[terminal::StyleToken::accent]);
            add_picker_color(colors, "prompt", theme[terminal::StyleToken::accent]);
            add_picker_color(colors, "pointer", theme[terminal::StyleToken::selection]);
            add_picker_color(colors, "marker", theme[terminal::StyleToken::success]);
            add_picker_color(colors, "info", theme[terminal::StyleToken::muted]);
            add_picker_color(colors, "border", theme[terminal::StyleToken::table_border]);
            add_picker_color(colors, "header", theme[terminal::StyleToken::secondary]);
            add_picker_color(colors, "footer", theme[terminal::StyleToken::muted]);
            add_picker_color(colors, "label", theme[terminal::StyleToken::accent]);
            add_picker_color(colors, "gutter", theme[terminal::StyleToken::subtle]);
            add_picker_background(colors, "bg+", theme[terminal::StyleToken::selection]);
            if (!colors.empty()) {
                std::string color_argument{"--color="};
                for (std::size_t index = 0; index < colors.size(); ++index) {
                    if (index != 0) color_argument.push_back(',');
                    color_argument += colors[index];
                }
                arguments.push_back(std::move(color_argument));
            }
        } else {
            arguments.emplace_back("--no-color");
        }

        std::vector<std::wstring> wide_arguments;
        wide_arguments.reserve(arguments.size());
        for (const auto& argument : arguments) {
            auto wide = win::widen(argument);
            if (!wide) return lua_failure(lua, wide.error());
            wide_arguments.push_back(std::move(*wide));
        }
        win::ProcessOptions options;
        options.stdin_text = std::move(input);
        options.capture_stderr = false;
        options.collect_stderr = false;
        auto selected = win::execute(executable->native(), wide_arguments, options);
        if (!selected) return lua_failure(lua, selected.error());

        auto output = lua.create_table();
        if (selected->exit_code == 1 || selected->exit_code == 130) return lua_success(lua, std::move(output));
        if (selected->exit_code != 0) {
            return lua_failure(lua, Error{ErrorKind::process,
                "fzf could not complete the selection", "exit code " + std::to_string(selected->exit_code)});
        }
        std::size_t output_index = 1;
        std::size_t offset = 0;
        bool read_expected_key = !expected_keys.empty();
        while (offset < selected->stdout_text.size()) {
            const auto end = selected->stdout_text.find('\n', offset);
            auto line = std::string_view(selected->stdout_text).substr(offset,
                end == std::string::npos ? std::string::npos : end - offset);
            if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
            if (read_expected_key) {
                output["key"] = std::string(line);
                read_expected_key = false;
                if (end == std::string::npos) break;
                offset = end + 1;
                continue;
            }
            const auto separator = line.find('\t');
            if (separator != std::string_view::npos) line = line.substr(0, separator);
            std::size_t index = 0;
            const auto parsed = std::from_chars(line.data(), line.data() + line.size(), index);
            if (parsed.ec == std::errc{} && parsed.ptr == line.data() + line.size() && index < items->size()) {
                output[output_index++] = (*items)[index].value;
            }
            if (end == std::string::npos) break;
            offset = end + 1;
        }
        return lua_success(lua, std::move(output));
    });

    constexpr struct SemanticBinding { std::string_view name; terminal::StyleToken token; } semantic_bindings[] = {
        {"primary", terminal::StyleToken::primary}, {"secondary", terminal::StyleToken::secondary},
        {"path", terminal::StyleToken::path}, {"url", terminal::StyleToken::url},
        {"command", terminal::StyleToken::command}, {"number", terminal::StyleToken::number},
        {"date", terminal::StyleToken::date}, {"duration", terminal::StyleToken::duration},
        {"size", terminal::StyleToken::size}, {"highlight", terminal::StyleToken::highlight},
    };
    for (const auto& binding : semantic_bindings) {
        ui.set_function(std::string(binding.name), [this, token = binding.token](const std::string& message) {
            require_ui(ui_).semantic_line(token, message);
        });
    }
}

} // namespace atlas::lua
