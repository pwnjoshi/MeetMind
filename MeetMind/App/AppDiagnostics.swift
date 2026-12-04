import Foundation

/// Diagnostic, benchmark and evaluation screens are opened by launch arguments. They exist only in Debug
/// builds and in the development IPA that CI builds with `MEETMIND_DIAGNOSTICS`; an App Store build never
/// opens them, whatever arguments it is launched with.
enum AppDiagnostics {
    #if DEBUG || MEETMIND_DIAGNOSTICS
    static let isAvailable = true
    #else
    static let isAvailable = false
    #endif

    static func requested(_ argument: String) -> Bool {
        isAvailable && ProcessInfo.processInfo.arguments.contains(argument)
    }
}
