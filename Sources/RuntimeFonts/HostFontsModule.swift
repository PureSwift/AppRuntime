import DynamicFiles
import DynamicFonts
import DynamicRuntime
import RuntimeHost

/// The fonts contract (`DynamicFonts`) for any host written in Swift:
/// `HostFontFace` over the host's `FontEngine`.
///
/// ```swift
/// HostFontsModule.register(in: runtime)
/// ```
///
/// Registering also makes the fonts in the bundle's `Fonts` folder
/// available by name, so configure `HostFiles` and set
/// `HostFontFace.engine` first. The contract needs no capability.
public enum HostFontsModule: HostModule {

    public static var contracts: [ContractDescriptor] {
        [FontFaceProxy.descriptor]
    }

    public static func register(in registrar: some ContractRegistrar) {
        FontFaceProxy.register(HostFontFace.self, in: registrar)
        registerBundleFonts()
    }

    /// Registers the font files in the bundle's `Fonts` folder, once. Does
    /// nothing if `HostFiles` has no bundle directory.
    public static func registerBundleFonts() {
        guard !registeredBundle,
              let folder = try? HostFiles.path(of: FileDirectory.bundle.rawValue, path: "Fonts") else { return }
        registeredBundle = true
        HostFontFace.register(fontFiles: HostFontFace.fontFiles(in: folder))
    }

    nonisolated(unsafe) static var registeredBundle = false
}
