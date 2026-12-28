#pragma once

#include "atlas/error.hpp"

#include <string_view>
#include <string>
#include <vector>

namespace atlas::win {

Result<std::vector<std::string>> recent_paths();
Status clear_recent();
Status shell_open(std::wstring_view target);

} // namespace atlas::win
