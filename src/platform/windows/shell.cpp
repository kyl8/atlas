#include "atlas/platform/shell.hpp"

#include "atlas/platform/utf.hpp"

#include <Windows.h>
#include <shellapi.h>

#include "atlas/platform/paths.hpp"

#include <algorithm>
#include <fstream>
#include <sstream>

namespace atlas::win {

namespace {
constexpr std::size_t max_recent = 30;

struct History {
    std::filesystem::path file;
    std::string original;
    std::vector<std::string> entries;
};

Result<History> history() {
    auto root = user_atlas_directory();
    if (!root) return std::unexpected(root.error());
    History data{*root / L"data" / L"recent.txt"};
    std::error_code error;
    if (!std::filesystem::exists(data.file, error) && !error) return data;
    if (std::filesystem::file_size(data.file, error) > 4 * 1024 * 1024 || error)
        return std::unexpected(Error{ErrorKind::io, "Cannot read recent history or file exceeds 4 MB"});
    std::ifstream input(data.file, std::ios::binary);
    if (!input) return std::unexpected(Error{ErrorKind::io, "Cannot read recent history"});
    data.original.assign(std::istreambuf_iterator<char>(input), {});
    std::istringstream lines(data.original);
    for (std::string line; data.entries.size() < max_recent && std::getline(lines, line);) {
        if (line.ends_with('\r')) line.pop_back();
        auto wide = widen(line);
        if (wide && std::filesystem::path(*wide).is_absolute() && !line.contains('\0'))
            data.entries.push_back(std::move(line));
    }
    return data;
}

void remember(const std::wstring& path) {
    if (GetEnvironmentVariableW(L"ATLAS_NO_HISTORY", nullptr, 0) || path.contains(L"://")) return;
    const auto text = narrow(path);
    if (!text || text->find_first_of("\r\n") != std::string::npos) return;
    auto data = history();
    if (!data) return;
    std::error_code error;
    std::filesystem::create_directories(data->file.parent_path(), error);
    if (error) return;
    std::string updated = *text + "\n";
    std::size_t count = 1;
    for (const auto& item : data->entries) {
        const auto wide = widen(item);
        if (!wide || _wcsicmp(wide->c_str(), path.c_str()) == 0) continue;
        updated += item + "\n";
        if (++count == max_recent) break;
    }
    if (updated != data->original) static_cast<void>(write_atomic(data->file, updated, data->original));
}
} // namespace

Result<std::vector<std::string>> recent_paths() {
    auto data = history();
    if (!data) return std::unexpected(data.error());
    return std::move(data->entries);
}

Status clear_recent() {
    auto data = history();
    if (!data) return std::unexpected(data.error());
    if (data->original.empty()) return {};
    return write_atomic(data->file, "", data->original);
}

Status shell_open(const std::wstring_view target) {
    std::wstring owned(target);
    const auto result = reinterpret_cast<std::intptr_t>(
        ShellExecuteW(nullptr, L"open", owned.c_str(), nullptr, nullptr, SW_SHOWNORMAL));
    if (result <= 32) {
        const auto code = static_cast<unsigned long>(result);
        return std::unexpected(Error{ErrorKind::windows, "Could not open the target", error_message(code), code});
    }
    remember(owned);
    return {};
}

} // namespace atlas::win
