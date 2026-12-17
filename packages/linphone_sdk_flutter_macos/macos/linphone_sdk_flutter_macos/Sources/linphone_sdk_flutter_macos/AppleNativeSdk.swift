import Darwin
import Foundation
import linphonesw

/// Flutter owns legacy Core iteration, while Dart FFI owners iterate manually.
/// Never run both against the same process-wide Liblinphone Factory.
enum AppleNativeSdk {
    private enum Mode: Equatable { case unused, legacy, advanced }

    static let conflictCode = "SDK_MODE_CONFLICT"
    private static var mode = Mode.unused
    private static weak var owner: AnyObject?
    private static var frameworkBundles: [Bundle] = []

    static func claimLegacy(for caller: AnyObject) throws {
        try requireLegacy(for: caller)
        if mode == .unused {
            mode = .legacy
            owner = caller
        }
    }

    static func finishLegacyShutdown(for caller: AnyObject) {
        guard mode == .legacy && owner === caller else { return }
        owner = nil
        mode = .unused
    }

    static func requireLegacy(for caller: AnyObject) throws {
        guard mode == .unused || (mode == .legacy && owner === caller) else {
            throw Failure(Self.conflictCode, "Use one Liblinphone API and one Flutter engine per app process.")
        }
    }

    /// Validates the linked SDK and its packaged resources without creating a Core.
    /// Retain the framework Bundle objects because the SDK looks up its resources
    /// by CFBundle identifier, not by the host app's working directory.
    static func prepare(for caller: AnyObject) throws {
        if mode == .advanced && owner === caller { return }
        if mode == .legacy {
            throw Failure(Self.conflictCode, "Shut down the managed SIP client before opening the direct SDK.")
        }
        guard mode == .unused else {
            throw Failure(Self.conflictCode, "Restart the app before changing Liblinphone API mode.")
        }

        // This call anchors the SwiftPM link and reads the compiled SDK version.
        let version = Core.getVersion
        guard version == "5.5.49" || version.hasPrefix("5.5.49-") else {
            throw Failure("SDK_VERSION_MISMATCH", "Expected the official Liblinphone 5.5.49 framework.")
        }
        let linphone = try framework(named: "linphone", id: "org.linphone.linphone")
        let belleSip = try framework(named: "belle-sip", id: "org.linphone.belle-sip")
        try requireResources(["rootca.pem", "identity_grammar.belr"], in: linphone)
        try requireResources(["sip_grammar.belr", "sdp_grammar.belr"], in: belleSip)
        try verifyLinkedImage(linphone)

        frameworkBundles = [linphone, belleSip]
        mode = .advanced
        owner = caller
    }

    private static func framework(named name: String, id: String) throws -> Bundle {
        guard let frameworks = Bundle.main.privateFrameworksURL,
              let bundle = Bundle(url: frameworks.appendingPathComponent("\(name).framework", isDirectory: true)),
              bundle.bundleIdentifier == id,
              let executable = bundle.executableURL,
              FileManager.default.isReadableFile(atPath: executable.path)
        else {
            throw Failure("SDK_BUNDLE_MISSING", "SwiftPM must embed \(name).framework in the Flutter app.")
        }
        return bundle
    }

    private static func requireResources(_ names: [String], in bundle: Bundle) throws {
        for name in names {
            let file = name as NSString
            guard let path = bundle.path(forResource: file.deletingPathExtension, ofType: file.pathExtension),
                  FileManager.default.isReadableFile(atPath: path)
            else {
                throw Failure("SDK_RESOURCE_MISSING", "The Liblinphone framework is missing \(name).")
            }
        }
    }

    private static func verifyLinkedImage(_ bundle: Bundle) throws {
        guard let url = bundle.executableURL else {
            throw Failure("SDK_BUNDLE_MISSING", "The embedded Liblinphone executable is missing.")
        }
        // Do not load an alternative copy. SwiftPM/Xcode must already link this image.
        guard let handle = dlopen(url.path, RTLD_NOW | RTLD_NOLOAD) else {
            throw Failure("SDK_NOT_LINKED", "The embedded Liblinphone framework is not linked to the app.")
        }
        defer { dlclose(handle) }

        for name in ["linphone_core_get_version", "linphone_factory_get", "linphone_factory_create_core_3",
                     "linphone_core_iterate", "linphone_core_unref"] {
            guard let symbol = dlsym(handle, name) else {
                throw Failure("SDK_SYMBOL_MISSING", "The embedded Liblinphone framework does not export \(name).")
            }
            var image = Dl_info()
            guard dladdr(UnsafeRawPointer(symbol), &image) != 0, let imagePath = image.dli_fname,
                  URL(fileURLWithPath: String(cString: imagePath)).resolvingSymlinksInPath().path
                    == url.resolvingSymlinksInPath().path
            else {
                throw Failure("SDK_IMAGE_MISMATCH", "Liblinphone symbols must come from the app's embedded SDK.")
            }
        }
    }

    struct Failure: Error {
        let code: String
        let message: String
        init(_ code: String, _ message: String) {
            self.code = code
            self.message = message
        }
    }
}
