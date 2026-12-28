function(run_help output_name)
    execute_process(
        COMMAND "${CMAKE_COMMAND}" -E env "USERPROFILE=${PROFILE}" "${ATLAS}" ${ARGN}
        OUTPUT_VARIABLE output
        ERROR_VARIABLE error
        RESULT_VARIABLE result)
    if(NOT result EQUAL 0)
        message(FATAL_ERROR "${ARGN} failed: ${error}")
    endif()
    set(${output_name} "${output}" PARENT_SCOPE)
endfunction()

function(require_text output expected context)
    string(FIND "${output}" "${expected}" position)
    if(position EQUAL -1)
        message(FATAL_ERROR "${context} did not contain '${expected}':\n${output}")
    endif()
endfunction()

run_help(global_help --help)
require_text("${global_help}" "Open a file, folder, or URL" "global help")
require_text("${global_help}" "Global options" "global help")
require_text("${global_help}" "Emit structured JSON" "global help")
require_text("${global_help}" "User commands" "global help")
require_text("${global_help}" "A user supplied command" "global user commands")

run_help(open_help help open)
require_text("${open_help}" "default Windows application" "open help")
require_text("${open_help}" "<path-or-url>" "open help")
require_text("${open_help}" "Windows Shell" "open help")
require_text("${open_help}" "atlas open ." "open help examples")
require_text("${open_help}" "default browser" "open help examples")

run_help(open_flag_help open --help)
require_text("${open_flag_help}" "atlas open ." "open --help")

run_help(search_help search --help)
require_text("${search_help}" "Everything search expression" "search help")
require_text("${search_help}" "-n <count>" "search help")
require_text("${search_help}" "/ad" "search help")
require_text("${search_help}" "--json" "search help")
require_text("${search_help}" "| fzf" "search help examples")

run_help(lua_help hello --help)
require_text("${lua_help}" "Lua command from" "Lua command help")
require_text("${lua_help}" "atlas hello [arguments]" "Lua command help")
