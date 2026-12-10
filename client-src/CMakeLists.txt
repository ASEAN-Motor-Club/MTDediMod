cmake_minimum_required(VERSION 3.22)
project(MotorTownClientMods)

# Client-side UE4SS C++ mod: the game-thread host for the egui overlay.
#
# Two targets over one source file, mirroring the overlay's cargo features:
#   MotorTownClientMods        admin package  (MT_CLIENT_ADMIN) — chat + aimed actions
#   MotorTownClientModsPlayer  player package (no define)       — teleport/emote only
# package-client copies the matching one to ue4ss/Mods/MotorTownClientMods/dlls/main.dll.
#
# No Boost: this target has no JSON, no HTTP and no config parser (settings
# live in Lua's ModConfig plus a flat sidecar file).

# Verbose tracing of every step into UE4SS.log. OFF by default: it is
# per-command formatting on the game thread, and a player package has no use
# for it. Enable for a local debug build: -DMT_CLIENT_VERBOSE_LOG=ON.
# It never changes UE4SS's global log level — only this mod's own lines.
option(MT_CLIENT_VERBOSE_LOG "Verbose MotorTownClientMods logging" OFF)

if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

if(NOT DEFINED UE4SS_SOURCE_DIR AND DEFINED ENV{UE4SS_SOURCE_DIR})
    set(UE4SS_SOURCE_DIR $ENV{UE4SS_SOURCE_DIR})
endif()

set(MTCLIENT_SRC
    "${CMAKE_CURRENT_SOURCE_DIR}/dllmain.cpp"
)
set(MTCLIENT_HDR
    "${CMAKE_CURRENT_SOURCE_DIR}/mt_client_api.h"
)

function(mtclient_configure target)
    target_link_libraries(${target} PRIVATE UE4SS)

    # Same include set the server target uses (src/CMakeLists.txt) — the UE4SS
    # target exports the rest of the deps/first headers.
    target_include_directories(${target} PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}
        ${UE4SS_SOURCE_DIR}/UE4SS/include
        ${UE4SS_SOURCE_DIR}/deps/first/Unreal/include
        ${UE4SS_SOURCE_DIR}/deps/first/LuaMadeSimple/include
        ${UE4SS_SOURCE_DIR}/deps/first/LuaRaw/include
        ${UE4SS_SOURCE_DIR}/deps/first/DynamicOutput/include
        ${UE4SS_SOURCE_DIR}/deps/first/Helpers/include
    )

    target_compile_features(${target} PRIVATE cxx_std_20)
    target_compile_definitions(${target} PRIVATE _CRT_SECURE_NO_WARNINGS)

    # /EHa: a UObject pointer that went stale between the queue write and the
    # tick raises an access violation. /EHa turns SEH into a catchable C++
    # exception, so one bad command cannot take the whole game down. This is
    # the same trade the server makes on TrafficNormalizer.cpp.
    target_compile_options(${target} PRIVATE /EHa)

    if(MT_CLIENT_VERBOSE_LOG)
        target_compile_definitions(${target} PRIVATE MT_CLIENT_VERBOSE_LOG=1)
    endif()
endfunction()

# ── admin build ──────────────────────────────────────────────────────────────
add_library(MotorTownClientMods SHARED ${MTCLIENT_SRC} ${MTCLIENT_HDR})
mtclient_configure(MotorTownClientMods)
target_compile_definitions(MotorTownClientMods PRIVATE MT_CLIENT_ADMIN=1)

# ── player build ─────────────────────────────────────────────────────────────
add_library(MotorTownClientModsPlayer SHARED ${MTCLIENT_SRC} ${MTCLIENT_HDR})
mtclient_configure(MotorTownClientModsPlayer)
