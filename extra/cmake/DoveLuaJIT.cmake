# Build out of tree with LuaJIT's own host tools, including DynASM.
set(lj_source "${love_SOURCE_DIR}/dependencies/LuaJIT")
if(NOT EXISTS "${lj_source}/src/lj_obj.h")
    message(FATAL_ERROR "Missing dependencies/LuaJIT. Run python build.py setup")
endif()
find_package(Git REQUIRED)
if(EXISTS "${lj_source}/.git")
    execute_process(COMMAND "${GIT_EXECUTABLE}" log -1 --format=%ct
        WORKING_DIRECTORY "${lj_source}" OUTPUT_VARIABLE lj_version OUTPUT_STRIP_TRAILING_WHITESPACE)
else()
    file(STRINGS "${lj_source}/.relver" lj_version LIMIT_COUNT 1)
endif()
if(NOT lj_version MATCHES "^[0-9]+$")
    message(FATAL_ERROR "Could not determine the pinned LuaJIT release")
endif()
message(STATUS "Dove LuaJIT 2.1.${lj_version} from ${lj_source}")
set(lj_dir "${CMAKE_CURRENT_BINARY_DIR}/dove-luajit")
file(GLOB_RECURSE lj_inputs CONFIGURE_DEPENDS "${lj_source}/src/*" "${lj_source}/dynasm/*")
file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/dove.relver" CONTENT "${lj_version}\n")
list(APPEND lj_inputs "${CMAKE_CURRENT_BINARY_DIR}/dove.relver")
set(lj_prepare
    COMMAND "${CMAKE_COMMAND}" -E rm -rf "${lj_dir}"
    COMMAND "${CMAKE_COMMAND}" -E copy_directory "${lj_source}/src" "${lj_dir}/src"
    COMMAND "${CMAKE_COMMAND}" -E copy_directory "${lj_source}/dynasm" "${lj_dir}/dynasm"
    COMMAND "${CMAKE_COMMAND}" -E copy "${CMAKE_CURRENT_BINARY_DIR}/dove.relver" "${lj_dir}/.relver")
if(NOT DOVE_PLAYER)
    set(lj_patch "${love_SOURCE_DIR}/dependencies/luajit-dev.patch")
    list(APPEND lj_inputs "${lj_patch}")
    list(APPEND lj_prepare COMMAND "${CMAKE_COMMAND}" -E env
        "GIT_CEILING_DIRECTORIES=${CMAKE_CURRENT_BINARY_DIR}"
        "${GIT_EXECUTABLE}" -C "${lj_dir}" apply --ignore-space-change "${lj_patch}")
endif()

if(MSVC)
    # megasource also declares an external project for its bundled copy.
    set_property(TARGET luajit PROPERTY EXCLUDE_FROM_ALL TRUE)
    set(MEGA_LUAJIT_INCLUDE "${lj_source}/src")
    set(MEGA_LUAJIT_LIB "${lj_dir}/src/lua51.lib")
    set(MEGA_LUAJIT_DLL "${lj_dir}/src/lua51.dll")
    file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/dove-luajit.cmd"
        "@echo off\nif not defined DevEnvDir call \"${MEGA_MSVC_VCVARSALL_BAT}\" ${MEGA_MSVC_VCVARSALL_BAT_ARG}\n"
        "cd /d \"${lj_dir}/src\" || exit /b 1\nmsvcbuild.bat amalg\n")
    set(lj_outputs "${MEGA_LUAJIT_LIB}" "${MEGA_LUAJIT_DLL}")
    set(lj_build "${CMAKE_CURRENT_BINARY_DIR}/dove-luajit.cmd")
else()
    find_program(lj_make NAMES gmake make REQUIRED)
    set(lj_build "${lj_make}" -C "${lj_dir}/src" BUILDMODE=dynamic LJCORE_O=ljamalg.o)
    if(ANDROID)
        get_filename_component(ndk_bin "${CMAKE_C_COMPILER}" DIRECTORY)
        string(REPLACE "-none-" "-" lj_triple "${CMAKE_C_COMPILER_TARGET}")
        set(lj_cc "${ndk_bin}/${lj_triple}-clang")
        set(lj_outputs "${lj_dir}/src/libluajit.so")
        list(APPEND lj_build HOST_CC=cc "STATIC_CC=${lj_cc}" "DYNAMIC_CC=${lj_cc} -fPIC"
            "TARGET_LD=${lj_cc}" "TARGET_STRIP=${CMAKE_STRIP}" TARGET_SONAME=libluajit.so
            "TARGET_SHLDFLAGS=-Wl,-z,max-page-size=16384" libluajit.so)
        # Keep the imported target visible to Gradle's native dependency scan.
        set_property(TARGET luajit PROPERTY IMPORTED_LOCATION "${lj_outputs}")
        set_property(TARGET luajit PROPERTY INTERFACE_INCLUDE_DIRECTORIES "${lj_source}/src")
        set(MEGA_LUAJIT_INCLUDE "${lj_source}/src")
        set(MEGA_LUAJIT_LIB luajit)
    else()
        set(LUAJIT_INCLUDE_DIR "${lj_source}/src")
        set(LUAJIT_LIBRARY "${lj_dir}/src/libluajit-5.1.so.2")
        set(lj_outputs "${LUAJIT_LIBRARY}")
        list(APPEND lj_build LUAJIT_SO=libluajit-5.1.so.2 libluajit-5.1.so.2)
        install(FILES "${LUAJIT_LIBRARY}" DESTINATION lib)
    endif()
endif()
add_custom_command(OUTPUT ${lj_outputs} ${lj_prepare}
    COMMAND ${lj_build} DEPENDS ${lj_inputs} "${CMAKE_CURRENT_LIST_FILE}"
    COMMENT "Building Dove LuaJIT 2.1.${lj_version}" VERBATIM)
add_custom_target(dove_luajit DEPENDS ${lj_outputs})
add_dependencies(lovedep::Lua dove_luajit)
