execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "USERPROFILE=${PROFILE}" "${ATLAS}" broken
    OUTPUT_VARIABLE output
    ERROR_VARIABLE error
    RESULT_VARIABLE result)

if(NOT result EQUAL 1)
    message(FATAL_ERROR "Lua error command returned ${result}: ${output}${error}")
endif()
if(NOT error MATCHES "Lua command 'broken' failed")
    message(FATAL_ERROR "friendly Lua error heading is missing: ${error}")
endif()
if(NOT error MATCHES "plugin: broken.lua" OR NOT error MATCHES "command: broken")
    message(FATAL_ERROR "Lua command context is missing: ${error}")
endif()
if(NOT error MATCHES "line: 3")
    message(FATAL_ERROR "Lua source line is missing: ${error}")
endif()
if(error MATCHES "stack traceback")
    message(FATAL_ERROR "normal Lua error leaked a traceback: ${error}")
endif()

execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "USERPROFILE=${PROFILE}" "${ATLAS}" broken --debug
    ERROR_VARIABLE debug_error
    RESULT_VARIABLE debug_result)
if(NOT debug_result EQUAL 1 OR NOT debug_error MATCHES "stack traceback")
    message(FATAL_ERROR "--debug did not expose the Lua traceback: ${debug_error}")
endif()
