# The host runtime: the libraries a host, such as LinuxAppRuntime, links to
# load an app and answer its contracts (Documentation/DynamicRuntime.md).
# Package.swift's targets of the same names, built as a system image has its
# Swift libraries: each a shared library in the Swift resource directory's
# platform directory, its module in the architecture directory beneath, and
# the C modules a directory each with their module maps, where the compiler
# finds them without being told.
#
# The GuestExports trait is off, as a host has it: the app's slice defines
# rt_dispatch and rt_finalize, not DynamicRuntime.
#
# The macros these modules expand are compiler plugins, built for the
# machine that compiles (AppRuntimeMacros.cmake). With APPRUNTIME_BUILD_MACROS
# they're built here and loaded from the build tree; when cross compiling,
# build them for the build machine and give the compiler their directory
# (-plugin-path).
#
# Needs, installed: Bluetooth and BluetoothGATT (PureSwift/Bluetooth), and
# CoreModel (PureSwift/CoreModel).

# The Swift resource directory's name for the system: `linux`.
if(NOT SWIFT_SYSTEM_NAME)
    string(TOLOWER "${CMAKE_SYSTEM_NAME}" SWIFT_SYSTEM_NAME)
endif()
# The directory of the resource directory that holds modules for the
# target's architecture. When cross compiling, set this (or
# CMAKE_SYSTEM_PROCESSOR) to the target's.
if(NOT SWIFT_SYSTEM_ARCH)
    set(SWIFT_SYSTEM_ARCH "${CMAKE_SYSTEM_PROCESSOR}")
endif()

set(APPRUNTIME_INSTALL_HOST_LIBDIR "lib/swift/${SWIFT_SYSTEM_NAME}" CACHE STRING
    "Where the host runtime's libraries install, under the prefix")
set(APPRUNTIME_INSTALL_SWIFTMODULEDIR "${APPRUNTIME_INSTALL_HOST_LIBDIR}/${SWIFT_SYSTEM_ARCH}" CACHE STRING
    "Where the host runtime's Swift modules install, under the prefix")
set(APPRUNTIME_INSTALL_CMODULEDIR "lib/swift" CACHE STRING
    "Where C modules (a directory each, with a module map) install, under the prefix")

# ---------------------------------------------------------------------------
# C modules
# ---------------------------------------------------------------------------

# The runtime's C half: the guest's view of the host's functions, and the
# executor. Shared, so every library over it has the one copy.
add_library(CRuntime SHARED
    Sources/CRuntime/rt.c
    Sources/CRuntime/executor.c)
target_include_directories(CRuntime PUBLIC
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/Sources/CRuntime/include>)
install(TARGETS CRuntime
    LIBRARY DESTINATION ${APPRUNTIME_INSTALL_HOST_LIBDIR})
install(FILES
        Sources/CRuntime/include/rt.h
        Sources/CRuntime/include/rt_guest.h
        Sources/CRuntime/include/module.modulemap
    DESTINATION ${APPRUNTIME_INSTALL_CMODULEDIR}/CRuntime)

# OpenGL ES 2.0 as a guest sees it: declarations only, which the host's GL
# library defines.
add_library(CGLES2 INTERFACE)
target_include_directories(CGLES2 INTERFACE
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/Sources/CGLES2/include>)
install(FILES
        Sources/CGLES2/include/gles2.h
        Sources/CGLES2/include/module.modulemap
    DESTINATION ${APPRUNTIME_INSTALL_CMODULEDIR}/CGLES2)

# ---------------------------------------------------------------------------
# Swift modules
# ---------------------------------------------------------------------------

# Adds one of the runtime's Swift libraries, from every Swift file under
# `directory`, as SwiftPM takes a target's sources.
# NO_MACROS for a module the plugins themselves link.
#   appruntime_add_library(<name> <directory> [NO_MACROS] [DEPENDS <library>...])
function(appruntime_add_library name directory)
    cmake_parse_arguments(PARSE_ARGV 2 ARG "NO_MACROS" "" "DEPENDS")
    file(GLOB_RECURSE sources CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/${directory}/*.swift")
    add_library(${name} SHARED ${sources})
    set_target_properties(${name} PROPERTIES
        Swift_MODULE_NAME ${name}
        INTERFACE_INCLUDE_DIRECTORIES ${CMAKE_Swift_MODULE_DIRECTORY})
    # Swift 6, as the package's tools version has it, and its targets share
    # `package` declarations.
    target_compile_options(${name} PRIVATE
        "SHELL:-swift-version 6"
        "SHELL:-package-name AppRuntime")
    if(ARG_DEPENDS)
        target_link_libraries(${name} PUBLIC ${ARG_DEPENDS})
    endif()
    if(APPRUNTIME_BUILD_MACROS AND NOT ARG_NO_MACROS)
        foreach(plugin IN ITEMS DynamicRuntimeMacros ObservationMacros)
            add_dependencies(${name} ${plugin})
            target_compile_options(${name} PRIVATE
                "SHELL:-load-plugin-library $<TARGET_FILE:${plugin}>")
        endforeach()
    endif()
    install(TARGETS ${name}
        LIBRARY DESTINATION ${APPRUNTIME_INSTALL_HOST_LIBDIR})
    install(FILES
            ${CMAKE_Swift_MODULE_DIRECTORY}/${name}.swiftmodule
            ${CMAKE_Swift_MODULE_DIRECTORY}/${name}.swiftdoc
        DESTINATION ${APPRUNTIME_INSTALL_SWIFTMODULEDIR}
        OPTIONAL)
endfunction()

# In dependency order, each with Package.swift's dependencies.
appruntime_add_library(RuntimeABI Sources/RuntimeABI NO_MACROS)
appruntime_add_library(DynamicRuntime Sources/DynamicRuntime
    DEPENDS CRuntime RuntimeABI)
appruntime_add_library(DynamicObservation Sources/DynamicObservation)
appruntime_add_library(RuntimeCore Sources/RuntimeCore
    DEPENDS RuntimeABI)
appruntime_add_library(RuntimeNative Sources/RuntimeNative
    DEPENDS CRuntime RuntimeCore DynamicRuntime)

# Contracts.
appruntime_add_library(DynamicFiles Contracts/DynamicFiles
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicDefaults Contracts/DynamicDefaults
    DEPENDS DynamicRuntime DynamicObservation)
appruntime_add_library(DynamicUI Contracts/DynamicUI
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicSwiftUI Sources/DynamicSwiftUI
    DEPENDS DynamicRuntime DynamicObservation DynamicUI)
appruntime_add_library(DynamicAudio Contracts/DynamicAudio
    DEPENDS DynamicRuntime DynamicFiles)
appruntime_add_library(DynamicBluetooth Contracts/DynamicBluetooth
    DEPENDS DynamicRuntime Bluetooth BluetoothGATT)
appruntime_add_library(DynamicCoreModel Sources/DynamicCoreModel
    DEPENDS DynamicRuntime DynamicObservation CoreModel)
appruntime_add_library(DynamicDevice Contracts/DynamicDevice
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicDocuments Contracts/DynamicDocuments
    DEPENDS DynamicRuntime DynamicFiles DynamicSwiftUI)
appruntime_add_library(DynamicFonts Contracts/DynamicFonts
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicFormatting Contracts/DynamicFormatting
    DEPENDS DynamicRuntime DynamicObservation)
appruntime_add_library(DynamicGraphics Contracts/DynamicGraphics
    DEPENDS DynamicRuntime CGLES2)
appruntime_add_library(DynamicLocation Contracts/DynamicLocation
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicMedia Contracts/DynamicMedia
    DEPENDS DynamicRuntime DynamicFiles DynamicSwiftUI DynamicUI)
appruntime_add_library(DynamicMotion Contracts/DynamicMotion
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicNFC Contracts/DynamicNFC
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicNetworking Contracts/DynamicNetworking
    DEPENDS DynamicRuntime)
appruntime_add_library(DynamicWebKit Sources/DynamicWebKit
    DEPENDS DynamicRuntime DynamicFiles DynamicSwiftUI DynamicUI)

# The host side.
appruntime_add_library(RuntimeHost Sources/RuntimeHost
    DEPENDS CRuntime RuntimeABI DynamicRuntime DynamicFiles DynamicDefaults RuntimeNative)
appruntime_add_library(RuntimeAudio Sources/RuntimeAudio
    DEPENDS DynamicAudio DynamicFiles DynamicRuntime RuntimeCore RuntimeHost)
appruntime_add_library(RuntimeCoreModel Sources/RuntimeCoreModel
    DEPENDS DynamicCoreModel DynamicRuntime RuntimeHost RuntimeNative CoreModel)
appruntime_add_library(RuntimeDocuments Sources/RuntimeDocuments
    DEPENDS DynamicDocuments DynamicFiles DynamicRuntime RuntimeHost)
appruntime_add_library(RuntimeFonts Sources/RuntimeFonts
    DEPENDS DynamicFonts DynamicFiles DynamicRuntime RuntimeCore RuntimeHost)
appruntime_add_library(RuntimeFormatting Sources/RuntimeFormatting
    DEPENDS DynamicFormatting DynamicRuntime RuntimeHost)
appruntime_add_library(RuntimeMedia Sources/RuntimeMedia
    DEPENDS DynamicMedia DynamicFiles DynamicRuntime RuntimeCore RuntimeHost)
appruntime_add_library(RuntimeNetworking Sources/RuntimeNetworking
    DEPENDS DynamicNetworking DynamicRuntime RuntimeHost RuntimeNative)
