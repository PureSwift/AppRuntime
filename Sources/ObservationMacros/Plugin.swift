// A plugin executable, which SwiftPM builds, has an entry point. A plugin
// library, which CMake builds and the compiler loads, has none: the compiler
// finds the macros in it by name.
#if !APPRUNTIME_MACROS_LIBRARY
import SwiftCompilerPlugin
#endif
import SwiftSyntaxMacros

#if !APPRUNTIME_MACROS_LIBRARY
@main
struct ObservationMacrosPlugin: CompilerPlugin {

    let providingMacros: [any Macro.Type] = [
        ObservableMacro.self,
        ObservationTrackedMacro.self,
        ObservationIgnoredMacro.self,
    ]
}
#endif
