#pragma once

#include "atlas/error.hpp"
#include <filesystem>

namespace atlas::cli { class Registry; }

namespace atlas::commands {

bool powershell_installed(const std::filesystem::path& managed);
Status register_completion_command(cli::Registry& registry);

} // namespace atlas::commands
