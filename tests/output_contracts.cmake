execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "USERPROFILE=${PROFILE}" "ATLAS_ES=${ES}" "${ATLAS}" search integration-query
    OUTPUT_VARIABLE output
    ERROR_VARIABLE error
    RESULT_VARIABLE result)
if(NOT result EQUAL 0)
    message(FATAL_ERROR "plain search failed: ${error}")
endif()
string(ASCII 27 escape)
string(FIND "${output}" "${escape}[" ansi_position)
if(NOT ansi_position EQUAL -1)
    message(FATAL_ERROR "redirected stdout contains ANSI sequences")
endif()
if(output MATCHES "Search|results|NAME[ \t]+PATH")
    message(FATAL_ERROR "redirected stdout contains human decoration: ${output}")
endif()
if(NOT output MATCHES "integration-query")
    message(FATAL_ERROR "redirected output lost raw search result")
endif()

execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "USERPROFILE=${PROFILE}" "ATLAS_ES=${ES}"
            "${ATLAS}" search wln --json --limit 3
    OUTPUT_VARIABLE fuzzy_output
    ERROR_VARIABLE fuzzy_error
    RESULT_VARIABLE fuzzy_result)
if(NOT fuzzy_result EQUAL 0)
    message(FATAL_ERROR "fuzzy search failed: ${fuzzy_error}")
endif()
string(FIND "${fuzzy_output}" "\"name\":\"wln.txt\"" fuzzy_exact)
string(FIND "${fuzzy_output}" "\"name\":\"Waluna\"" fuzzy_close)
string(FIND "${fuzzy_output}" "\"name\":\"wide-long-name.txt\"" fuzzy_distant)
if(fuzzy_exact LESS 0 OR fuzzy_close LESS fuzzy_exact OR fuzzy_distant LESS fuzzy_close)
    message(FATAL_ERROR "fuzzy search ranking is not relevance ordered: ${fuzzy_output}")
endif()

execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "NO_COLOR=1" "${ATLAS}" --color=auto --version
    OUTPUT_VARIABLE no_color_output
    RESULT_VARIABLE no_color_result)
string(FIND "${no_color_output}" "${escape}[" no_color_position)
if(NOT no_color_result EQUAL 0 OR NOT no_color_position EQUAL -1)
    message(FATAL_ERROR "NO_COLOR contract failed")
endif()

execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env "USERPROFILE=${THEME_PROFILE}" "${ATLAS}" theme preview custom --color=always
    OUTPUT_VARIABLE color_output
    ERROR_VARIABLE color_error
    RESULT_VARIABLE color_result)
string(FIND "${color_output}" "${escape}[" color_position)
if(NOT color_result EQUAL 0 OR color_position EQUAL -1)
    message(FATAL_ERROR "forced color/theme preview contract failed: ${color_error}")
endif()

if(NOT color_output MATCHES "cute-test" OR NOT color_output MATCHES "Palette" OR color_output MATCHES "#010203")
    message(FATAL_ERROR "theme art preview contract failed: ${color_error}")
endif()
