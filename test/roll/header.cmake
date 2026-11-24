function(run)
  execute_process(COMMAND ${ARGV} RESULT_VARIABLE result OUTPUT_VARIABLE stdout
                  ERROR_VARIABLE stderr TIMEOUT 30)
  if(NOT result STREQUAL "0")
    message(FATAL_ERROR "${ARGV}: ${result}\n${stdout}${stderr}")
  endif()
endfunction()

set(root "${WORK}/header-contract")
file(MAKE_DIRECTORY "${root}")
file(WRITE "${root}/config.dice" "(schema 1)\n")
run("${DICE}" "${root}/config.dice" -o "${root}")
set(flags -std=gnu11 -D_GNU_SOURCE -Wall -Wextra -Werror
          "-I${root}" "-I${SOURCE}/include"
          "-I${SOURCE}/deps/libvsync/include")

# Defining the flag without supplying the configuration must fail at the
# first Dice header, including headers containing only identifier constants.
foreach(header compiler.h types.h pubsub.h module.h chains/capture.h
               chains/intercept.h events/dice.h events/cxa.h)
  file(WRITE "${root}/missing.c" "#include <dice/${header}>\n")
  execute_process(COMMAND "${CC}" ${flags} -DDICE_ROLLED=1 -c
                  "${root}/missing.c" -o "${root}/missing.o"
                  RESULT_VARIABLE result ERROR_VARIABLE stderr)
  if(result STREQUAL "0" OR NOT stderr MATCHES
      "DICE_ROLLED requires dice/roll.h or generated dice.h first")
    message(FATAL_ERROR "Missing header diagnostic for ${header}: ${stderr}")
  endif()
endforeach()

foreach(header dice.h dice/roll.h)
  file(WRITE "${root}/configured.c"
    "#include <${header}>\n#include <dice/module.h>\n"
    "#include <dice/chains/capture.h>\n"
    "STATIC_ASSERT(CHAIN_CAPTURE_EVENT == 4, \"configured IDs\");\n")
  run("${CC}" ${flags} -DDICE_ROLLED=1 -c "${root}/configured.c"
      -o "${root}/configured.o")
  # Including the configuration itself opts into generated mode too.
  run("${CC}" ${flags} -c "${root}/configured.c"
      -o "${root}/configured.o")
endforeach()

file(WRITE "${root}/forced.c" "#include <dice/module.h>\n")
run("${CC}" ${flags} -DDICE_ROLLED=1 -include dice/roll.h -c
    "${root}/forced.c" -o "${root}/forced.o")

# Ordinary sources continue using their existing includes and fixed IDs.
file(WRITE "${root}/ordinary.c"
  "#include <dice/module.h>\n#include <dice/chains/capture.h>\n"
  "#ifdef DICE_ROLLED\n#error ordinary source opted into generated mode\n#endif\n"
  "STATIC_ASSERT(CHAIN_CAPTURE_EVENT == 4, \"ordinary IDs\");\n")
run("${CC}" ${flags} -c "${root}/ordinary.c" -o "${root}/ordinary.o")

# Compare every ID (including aliases) against the single-header output.
file(WRITE "${root}/named.dice"
  "(schema 1) (events (EVENT_User 201)) (chains (CHAIN_USER 21))\n")
run("${DICE}" "${root}/named.dice" -o "${root}" --name app)
file(READ "${root}/app.h" combined)
run("${DICE}" "${root}/named.dice" -o "${root}" --name app --ids-header app-ids.h)
file(READ "${root}/app.h" split)
file(READ "${root}/app-ids.h" ids)
execute_process(COMMAND "${DICE}" --query "${root}/named.dice"
                OUTPUT_VARIABLE query COMMAND_ERROR_IS_FATAL ANY)
string(REGEX MATCHALL "(event|chain) [A-Za-z_0-9]+ [0-9]+\n" entries "${query}")
foreach(entry IN LISTS entries)
  string(REGEX REPLACE "^(event|chain) " "#define " def "${entry}")
  string(FIND "${ids}" "${def}" standalone)
  string(FIND "${combined}" "${def}" original)
  string(FIND "${split}" "${def}" duplicate)
  if(standalone LESS 0 OR original LESS 0 OR NOT duplicate EQUAL -1)
    message(FATAL_ERROR "Missing or duplicated ID: ${def}")
  endif()
endforeach()

file(WRITE "${root}/guest.S" [=[
#include "app-ids.h"
#include "app-ids.h"
#if EVENT_User != 201 || CHAIN_USER != 21 || CAPTURE_EVENT != 4
#error incorrect IDs
#endif
#ifdef DICE_ROLLED
#error standalone IDs header enabled the runtime
#endif
.long EVENT_User, CHAIN_USER, CAPTURE_EVENT
]=])
run("${CC}" -nostdinc -c "${root}/guest.S" -o "${root}/guest.o")
file(WRITE "${root}/split.c"
  "#include \"app-ids.h\"\n#include \"app.h\"\n"
  "_Static_assert(EVENT_User == 201 && CAPTURE_EVENT == 4, \"configured IDs\");\n")
run("${CC}" ${flags} -c "${root}/split.c" -o "${root}/split.o")

# Mixing registries is an error even without warnings-as-errors.
file(COPY "${root}/app-ids.h" DESTINATION "${root}/saved")
run("${DICE}" "${root}/named.dice" -o "${root}/combined" --name app)
run("${DICE}" "${root}/config.dice" -o "${root}/other" --ids-header other-ids.h)
configure_file("${root}/other/other-ids.h" "${root}/app-ids.h" COPYONLY)
function(expect_mismatch first second)
  file(WRITE "${root}/mixed.c" "#include \"${first}\"\n#include \"${second}\"\n")
  execute_process(COMMAND "${CC}" ${flags} -Wno-error -E "${root}/mixed.c"
                  OUTPUT_QUIET RESULT_VARIABLE result ERROR_VARIABLE stderr)
  if(result STREQUAL "0" OR NOT stderr MATCHES "IDs header does not match")
    message(FATAL_ERROR "Missing mismatch diagnostic for ${first} and ${second}: ${stderr}")
  endif()
endfunction()
expect_mismatch("saved/app-ids.h" "other/other-ids.h")
expect_mismatch("other/other-ids.h" "saved/app-ids.h")
expect_mismatch("saved/app-ids.h" "app.h")
expect_mismatch("saved/app-ids.h" "other/dice.h")
expect_mismatch("combined/app.h" "other/other-ids.h")
expect_mismatch("other/other-ids.h" "combined/app.h")

file(APPEND "${root}/named.dice" "(mempool-size 2Mi)\n")
run("${DICE}" "${root}/named.dice" -o "${root}/different-runtime" --name app)
run("${DICE}" "${root}/named.dice" -o "${root}/different-runtime" --name same --ids-header wire.h)
run("${CMAKE_COMMAND}" -E compare_files "${root}/saved/app-ids.h" "${root}/different-runtime/wire.h")
file(WRITE "${root}/same-ids.c"
     "#include \"saved/app-ids.h\"\n#include \"different-runtime/app.h\"\n")
run("${CC}" ${flags} -c "${root}/same-ids.c" -o "${root}/same-ids.o")
