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
option(DOVE_ASYNC_JIT "Build the experimental Windows x64 Dev side trace assembler" OFF)
set(lj_patches "${love_SOURCE_DIR}/dependencies/luajit-runtime.patch")
string(TOLOWER "${CMAKE_SYSTEM_PROCESSOR}" lj_processor)
if(CMAKE_SIZEOF_VOID_P EQUAL 8 AND
   (lj_processor MATCHES "^(x86_64|amd64|aarch64|arm64)$" OR
    CMAKE_C_COMPILER_ARCHITECTURE_ID STREQUAL "x64" OR ANDROID_ABI STREQUAL "arm64-v8a"))
    list(APPEND lj_patches "${love_SOURCE_DIR}/dependencies/luajit-resume.patch")
    set_property(SOURCE src/modules/love/love.cpp APPEND PROPERTY COMPILE_DEFINITIONS DOVE_VM_RESUME)
endif()
if(NOT DOVE_PLAYER)
    list(APPEND lj_patches "${love_SOURCE_DIR}/dependencies/luajit-dev.patch")
endif()
if(DOVE_ASYNC_JIT)
    if(DOVE_PLAYER OR NOT MSVC OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8 OR
       NOT CMAKE_C_COMPILER_ARCHITECTURE_ID STREQUAL "x64")
        message(FATAL_ERROR "DOVE_ASYNC_JIT requires a Windows x64 MSVC Dev build")
    endif()
    list(APPEND lj_patches "${love_SOURCE_DIR}/dependencies/luajit-async.patch")
endif()
list(APPEND lj_patches "${love_SOURCE_DIR}/dependencies/luajit-yield.patch")
foreach(lj_patch IN LISTS lj_patches)
    list(APPEND lj_inputs "${lj_patch}")
    list(APPEND lj_prepare COMMAND "${CMAKE_COMMAND}" -E env
        "GIT_CEILING_DIRECTORIES=${CMAKE_CURRENT_BINARY_DIR}"
        "${GIT_EXECUTABLE}" -C "${lj_dir}" apply --ignore-space-change "${lj_patch}")
endforeach()

# Public headers are also needed by the launchers. Only liblove links the VM.
target_include_directories(lovedep::Lua INTERFACE "${lj_source}/src")
if(MSVC)
    # megasource installs plain Lua 5.1 even when the engine uses LuaJIT.
    set_property(DIRECTORY "${CMAKE_BINARY_DIR}/lua51" PROPERTY EXCLUDE_FROM_ALL TRUE)
    set_property(TARGET luajit PROPERTY EXCLUDE_FROM_ALL TRUE)
    set(DOVE_LUAJIT_ARCHIVE "${lj_dir}/src/lua51.lib")
    set(lj_flags "/MD")
    if(DOVE_PLAYER)
        string(APPEND lj_flags " /GL /Gy /Gw")
    endif()
    # "mixed" exports the Lua API from love.dll. Use its CRT for the CLI too.
    file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/dove-luajit.cmd"
        "@echo off\nsetlocal\nif not defined DevEnvDir call \"${MEGA_MSVC_VCVARSALL_BAT}\" ${MEGA_MSVC_VCVARSALL_BAT_ARG}\n"
        "set \"CL=%CL% ${lj_flags}\"\ncd /d \"${lj_dir}/src\" || exit /b 1\n"
        "call msvcbuild.bat amalg mixed\nif not exist luajit.exe exit /b 1\n")
    set(lj_build "${CMAKE_CURRENT_BINARY_DIR}/dove-luajit.cmd")
else()
    find_program(lj_make NAMES gmake make REQUIRED)
    set(DOVE_LUAJIT_ARCHIVE "${lj_dir}/src/libluajit.a")
    set(lj_cc "${CMAKE_C_COMPILER}")
    if(ANDROID)
        get_filename_component(ndk_bin "${CMAKE_C_COMPILER}" DIRECTORY)
        string(REPLACE "-none-" "-" lj_triple "${CMAKE_C_COMPILER_TARGET}")
        set(lj_cc "${ndk_bin}/${lj_triple}-clang")
    endif()
    set(lj_build "${lj_make}" -C "${lj_dir}/src" BUILDMODE=static LJCORE_O=ljamalg.o
        HOST_CC=cc "STATIC_CC=${lj_cc} -fPIC" "TARGET_AR=${CMAKE_AR} rcs" libluajit.a)
endif()
add_custom_command(OUTPUT "${DOVE_LUAJIT_ARCHIVE}" ${lj_prepare}
    COMMAND ${lj_build} DEPENDS ${lj_inputs} "${CMAKE_CURRENT_LIST_FILE}"
    COMMENT "Building static Dove LuaJIT 2.1.${lj_version}" VERBATIM)
add_custom_target(dove_luajit DEPENDS "${DOVE_LUAJIT_ARCHIVE}")
add_dependencies(lovedep::Lua dove_luajit)
