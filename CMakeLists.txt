cmake_minimum_required(VERSION 3.25)

project(atlas VERSION 1.2.0 LANGUAGES CXX)

if(NOT WIN32)
    message(FATAL_ERROR "Atlas currently supports Windows only")
endif()

find_package(Lua 5.4 REQUIRED)
find_package(sol2 CONFIG REQUIRED)

add_library(atlas_core STATIC
    src/app/app.cpp
    src/cli/parser.cpp
    src/cli/options.cpp
    src/cli/registry.cpp
    src/completion.cpp
    src/fuzzy.cpp
    src/commands/builtins.cpp
    src/commands/completion.cpp
    src/commands/files.cpp
    src/lua/bindings.cpp
    src/lua/errors.cpp
    src/lua/runtime.cpp
    src/lua/theme.cpp
    src/platform/windows/paths.cpp
    src/platform/windows/process.cpp
    src/platform/windows/service.cpp
    src/platform/windows/shell.cpp
    src/platform/windows/utf.cpp
    src/terminal/formatter.cpp
    src/terminal/image.cpp
    src/terminal/layout.cpp
    src/terminal/screens.cpp
    src/terminal/terminal.cpp
    src/terminal/theme.cpp
    src/terminal/ui.cpp
    src/tools.cpp
)

target_include_directories(atlas_core PUBLIC include)
target_include_directories(atlas_core SYSTEM PUBLIC ${LUA_INCLUDE_DIR})
target_link_libraries(atlas_core PUBLIC ${LUA_LIBRARIES} sol2::sol2 PRIVATE Shell32 Windowscodecs Ole32 Advapi32 Version)
target_compile_features(atlas_core PUBLIC cxx_std_23)
target_compile_definitions(atlas_core PUBLIC SOL_ALL_SAFETIES_ON=1 PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN ATLAS_VERSION="${PROJECT_VERSION}")

add_executable(atlas src/main.cpp resources/atlas.manifest)
target_link_libraries(atlas PRIVATE atlas_core)

if(MSVC)
    foreach(target atlas_core atlas)
        target_compile_options(${target} PRIVATE /W4 /WX /permissive- /utf-8 /EHsc /Zc:__cplusplus)
    endforeach()
endif()

install(TARGETS atlas RUNTIME DESTINATION bin)
install(DIRECTORY themes/ DESTINATION share/atlas/themes)
install(DIRECTORY scripts/commands/ DESTINATION share/atlas/commands)
install(DIRECTORY scripts/plugins/ DESTINATION share/atlas/plugins FILES_MATCHING PATTERN "*.lua")
install(DIRECTORY scripts/shell/ DESTINATION share/atlas/shell)
install(FILES THIRD_PARTY_NOTICES.md DESTINATION share/atlas)

include(CTest)
if(BUILD_TESTING)
    add_executable(atlas_tests tests/tests.cpp)
    target_link_libraries(atlas_tests PRIVATE atlas_core)
    target_compile_definitions(atlas_tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
    add_executable(atlas_test_helper tests/process_helper.cpp)
    target_compile_features(atlas_test_helper PRIVATE cxx_std_23)
    add_executable(atlas_console_probe tests/console_probe.cpp)
    target_link_libraries(atlas_console_probe PRIVATE atlas_core)
    if(MSVC)
        target_compile_options(atlas_test_helper PRIVATE /utf-8)
        target_compile_options(atlas_tests PRIVATE /utf-8)
    endif()
    add_test(NAME unit COMMAND atlas_tests "$<TARGET_FILE:atlas_test_helper>")
    foreach(contract IN ITEMS help lua_error output project)
        set(profile profile)
        if(contract STREQUAL "lua_error")
            set(profile error-profile)
        endif()
        set(script "${contract}_contract")
        if(contract STREQUAL "output")
            set(script output_contracts)
        endif()
        add_test(NAME ${contract} COMMAND "${CMAKE_COMMAND}"
            "-DATLAS=$<TARGET_FILE:atlas>" "-DES=$<TARGET_FILE:atlas_test_helper>"
            "-DPROFILE=${CMAKE_CURRENT_SOURCE_DIR}/tests/${profile}"
            "-DTHEME_PROFILE=${CMAKE_CURRENT_SOURCE_DIR}/tests/theme-profile"
            "-DSOURCE=${CMAKE_CURRENT_SOURCE_DIR}" "-DWORK=${CMAKE_CURRENT_BINARY_DIR}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/${script}.cmake")
    endforeach()
    function(atlas_powershell_test name script)
        add_test(NAME ${name} COMMAND powershell.exe -NoProfile -NonInteractive
            -File "${CMAKE_CURRENT_SOURCE_DIR}/tests/${script}.ps1" "$<TARGET_FILE:atlas>" ${ARGN})
    endfunction()
    atlas_powershell_test(completion completion_contract "${CMAKE_CURRENT_BINARY_DIR}")
    atlas_powershell_test(theme theme_persistence "${CMAKE_CURRENT_BINARY_DIR}")
    atlas_powershell_test(tools tools_search_contract "$<TARGET_FILE:atlas_test_helper>" "${CMAKE_CURRENT_BINARY_DIR}")
    atlas_powershell_test(ui ui_contract "$<TARGET_FILE:atlas_test_helper>" "$<TARGET_FILE:atlas_console_probe>"
        "${CMAKE_CURRENT_SOURCE_DIR}" "${CMAKE_CURRENT_BINARY_DIR}")
    atlas_powershell_test(plugins plugins)
    atlas_powershell_test(integration integration "$<TARGET_FILE:atlas_test_helper>" "$<TARGET_FILE:atlas_console_probe>")
endif()
