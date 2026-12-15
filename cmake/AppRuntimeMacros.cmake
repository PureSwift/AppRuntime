# The compiler plugins that implement the runtime's macros: #DynamicRuntime
# and #DynamicCallback (DynamicRuntimeMacros), and @Observable and its
# companions (ObservationMacros).
#
# A plugin runs in the compiler, so it's built for the machine that
# compiles. For a native build the host runtime loads them from the build
# tree. When cross compiling, configure a build of these alone with the
# build machine's toolchain:
#
#     cmake -B build-macros -G Ninja -DAPPRUNTIME_BUILD_MACROS=ON \
#         -DAPPRUNTIME_BUILD_LAUNCHER=OFF
#
# and give the cross build's compiler the directory they install in
# (lib/swift/host/plugins) with -plugin-path.
#
# They're built against the toolchain's own swift-syntax, the modules and
# libraries in its lib/swift/host, which is what loads them.

if(NOT SWIFT_SYSTEM_NAME)
    string(TOLOWER "${CMAKE_SYSTEM_NAME}" SWIFT_SYSTEM_NAME)
endif()

get_filename_component(APPRUNTIME_SWIFT_BIN_DIR "${CMAKE_Swift_COMPILER}" DIRECTORY)
set(APPRUNTIME_SWIFT_SYNTAX_DIR "${APPRUNTIME_SWIFT_BIN_DIR}/../lib/swift/host" CACHE PATH
    "The toolchain's swift-syntax: its modules and libraries")
if(NOT EXISTS "${APPRUNTIME_SWIFT_SYNTAX_DIR}/SwiftSyntaxMacros.swiftmodule")
    message(FATAL_ERROR "No swift-syntax in ${APPRUNTIME_SWIFT_SYNTAX_DIR}; set APPRUNTIME_SWIFT_SYNTAX_DIR to the toolchain's lib/swift/host")
endif()

# DynamicRuntimeMacros reads RuntimeABI's descriptions of the ABI. The host
# runtime's RuntimeABI is the one when it's built for this machine; on its
# own, the plugin has a copy of its own.
if(NOT TARGET RuntimeABI)
    file(GLOB_RECURSE APPRUNTIME_RUNTIME_ABI_SOURCES CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/Sources/RuntimeABI/*.swift")
    add_library(RuntimeABI STATIC ${APPRUNTIME_RUNTIME_ABI_SOURCES})
    set_target_properties(RuntimeABI PROPERTIES
        Swift_MODULE_NAME RuntimeABI
        POSITION_INDEPENDENT_CODE ON
        INTERFACE_INCLUDE_DIRECTORIES ${CMAKE_Swift_MODULE_DIRECTORY})
    target_compile_options(RuntimeABI PRIVATE
        "SHELL:-swift-version 6"
        "SHELL:-package-name AppRuntime")
endif()

# Adds a plugin library from the Swift files in Sources/<name>.
#   appruntime_add_macros(<name> [DEPENDS <library>...])
function(appruntime_add_macros name)
    cmake_parse_arguments(PARSE_ARGV 1 ARG "" "" "DEPENDS")
    file(GLOB_RECURSE sources CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/Sources/${name}/*.swift")
    add_library(${name} SHARED ${sources})
    set_target_properties(${name} PROPERTIES
        Swift_MODULE_NAME ${name}
        # Installed into lib/swift/host/plugins: swift-syntax is in
        # lib/swift/host, and the runtime in lib/swift/<system>, or in the
        # toolchain's own, where a toolchain's build tree has them.
        INSTALL_RPATH "$ORIGIN/..:$ORIGIN/../../${SWIFT_SYSTEM_NAME}:${APPRUNTIME_SWIFT_SYNTAX_DIR}"
        BUILD_RPATH "${APPRUNTIME_SWIFT_SYNTAX_DIR}")
    target_compile_options(${name} PRIVATE
        "SHELL:-swift-version 6"
        "SHELL:-package-name AppRuntime"
        -parse-as-library
        "SHELL:-I ${APPRUNTIME_SWIFT_SYNTAX_DIR}")
    # No entry point: the compiler loads the library and finds the macros.
    target_compile_definitions(${name} PRIVATE
        APPRUNTIME_MACROS_LIBRARY)
    target_link_directories(${name} PRIVATE
        "${APPRUNTIME_SWIFT_SYNTAX_DIR}")
    target_link_libraries(${name} PRIVATE
        SwiftSyntax SwiftSyntaxBuilder SwiftSyntaxMacros SwiftDiagnostics
        ${ARG_DEPENDS})
    install(TARGETS ${name}
        LIBRARY DESTINATION lib/swift/host/plugins)
endfunction()

appruntime_add_macros(DynamicRuntimeMacros DEPENDS RuntimeABI)
appruntime_add_macros(ObservationMacros)
