import AVFoundation
import Flutter
import Foundation

public final class LinphoneSdkFlutterIosPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private let engine = LinphoneEngine()
    private let methodChannel: FlutterMethodChannel
    private let eventChannel: FlutterEventChannel
    private var sink: FlutterEventSink?
    private var detached = false

    private init(methodChannel: FlutterMethodChannel, eventChannel: FlutterEventChannel) {
        self.methodChannel = methodChannel
        self.eventChannel = eventChannel
        super.init()
        engine.onEvent = { [weak self] event in self?.emit(event) }
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let methods = FlutterMethodChannel(
            name: "linphone_sdk_flutter/methods", binaryMessenger: registrar.messenger()
        )
        let events = FlutterEventChannel(
            name: "linphone_sdk_flutter/events", binaryMessenger: registrar.messenger()
        )
        let instance = LinphoneSdkFlutterIosPlugin(methodChannel: methods, eventChannel: events)
        registrar.addMethodCallDelegate(instance, channel: methods)
        events.setStreamHandler(instance)
        // Flutter only calls the engine-detach hook on published plugin instances.
        registrar.publish(instance)
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        detached = true
        eventChannel.setStreamHandler(nil)
        methodChannel.setMethodCallHandler(nil)
        sink = nil
        engine.shutdown()
        AppleNativeSdk.finishLegacyShutdown(for: self)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.handle(call, result: result) }
            return
        }
        guard !detached else {
            result(FlutterError(code: "ENGINE_DETACHED", message: "The Flutter engine is detached.", details: nil))
            return
        }
        do {
            switch call.method {
            case "requestMicrophonePermission":
                requestMicrophonePermission(result)
                return
            case "prepareNativeSdk":
                result(try AppleNativeSdk.prepare(for: self))
                return
            case "register", "addAccount":
                let args = try arguments(call)
                let options = try ManagedAccountOptions(args)
                try AppleNativeSdk.claimLegacy(for: self)
                let isRegisterAccount = call.method == "register"
                let id = try engine.register(
                    identity: string(args, "identity"),
                    registrar: string(args, "registrar"),
                    username: string(args, "username"),
                    password: string(args, "password", trim: false),
                    transport: string(args, "transport"),
                    isRegisterAccount: isRegisterAccount,
                    options: options
                )
                result(isRegisterAccount ? nil : id)
                return
            case "removeAccount":
                try AppleNativeSdk.requireLegacy(for: self)
                try engine.removeAccount(string(arguments(call), "accountId"))
            case "unregister":
                try AppleNativeSdk.requireLegacy(for: self)
                try engine.unregister()
            case "dial":
                try AppleNativeSdk.requireLegacy(for: self)
                try requireMicrophone()
                try engine.dial(uri: string(arguments(call), "uri"))
            case "answer":
                try AppleNativeSdk.requireLegacy(for: self)
                try requireMicrophone()
                try engine.answer()
            case "hangUp":
                try AppleNativeSdk.requireLegacy(for: self)
                try engine.hangUp()
            case "mute":
                try AppleNativeSdk.requireLegacy(for: self)
                let args = try arguments(call)
                guard let muted = args["muted"] as? Bool else {
                    throw BridgeFailure("INVALID_ARGUMENT", "muted must be a boolean.")
                }
                try engine.mute(muted)
            case "shutdown":
                try AppleNativeSdk.requireLegacy(for: self)
                engine.shutdown()
                AppleNativeSdk.finishLegacyShutdown(for: self)
            default:
                guard ManagedCallControls.methods.contains(call.method) else {
                    result(FlutterMethodNotImplemented)
                    return
                }
                if ManagedCallControls.coreStarters.contains(call.method) {
                    try AppleNativeSdk.claimLegacy(for: self)
                } else {
                    try AppleNativeSdk.requireLegacy(for: self)
                }
                if ["dialCall", "answerCall"].contains(call.method) { try requireMicrophone() }
                result(try engine.manage(call.method, args: call.arguments as? [String: Any] ?? [:]))
                return
            }
            result(nil)
        } catch let error as AppleNativeSdk.Failure {
            result(FlutterError(code: error.code, message: error.message, details: nil))
        } catch let error as BridgeFailure {
            result(FlutterError(code: error.code, message: error.message, details: nil))
        } catch let error as ManagedCallFailure {
            result(FlutterError(code: error.code, message: error.message, details: nil))
        } catch {
            // Native errors can expose SIP credentials or addresses. Do not forward them.
            result(FlutterError(
                code: "SDK_ERROR",
                message: "Liblinphone could not complete the operation.",
                details: nil
            ))
        }
    }

    public func onListen(
        withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
    ) -> FlutterError? {
        sink = events
        for event in engine.currentStates() { emit(event) }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        sink = nil
        return nil
    }

    private func emit(_ event: [String: Any]) {
        guard !detached else { return }
        sink?(event)
    }

    private func arguments(_ call: FlutterMethodCall) throws -> [String: Any] {
        guard let args = call.arguments as? [String: Any] else {
            throw BridgeFailure("INVALID_ARGUMENT", "Expected named arguments.")
        }
        return args
    }

    private func string(_ args: [String: Any], _ key: String, trim: Bool = true) throws -> String {
        guard let raw = args[key] as? String, !raw.contains("\0") else {
            throw BridgeFailure("INVALID_ARGUMENT", "Missing or invalid \(key).")
        }
        let value = trim ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : raw
        guard !value.isEmpty else {
            throw BridgeFailure("INVALID_ARGUMENT", "Missing \(key).")
        }
        return value
    }

    private func requireMicrophone() throws {
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = AVAudioApplication.shared.recordPermission == .granted
        } else {
            granted = AVAudioSession.sharedInstance().recordPermission == .granted
        }
        guard granted else {
            throw BridgeFailure("MIC_PERMISSION", "Grant microphone access before calling.")
        }
    }

    private func requestMicrophonePermission(_ result: @escaping FlutterResult) {
        // Without the purpose string iOS terminates the host on a permission request.
        guard
            let description = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription")
                as? String,
            !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            result(FlutterError(
                code: "MIC_PERMISSION",
                message: "Add NSMicrophoneUsageDescription to the iOS app's Info.plist.",
                details: nil
            ))
            return
        }

        let complete: (Bool) -> Void = { granted in
            DispatchQueue.main.async { result(granted) }
        }
        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission(completionHandler: complete)
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission(complete)
        }
    }
}
