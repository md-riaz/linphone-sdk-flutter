import AVFoundation
import FlutterMacOS
import Foundation
import linphonesw

/// Maps the common Flutter channel contract onto the official Apple Swift bindings.
/// All Liblinphone operations, including iterate(), run on the main run loop.
public final class LinphoneSdkFlutterMacosPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private let engine = SipEngine()
    private var events: FlutterEventSink?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let plugin = LinphoneSdkFlutterMacosPlugin()
        let methods = FlutterMethodChannel(
            name: "linphone_sdk_flutter/methods", binaryMessenger: registrar.messenger
        )
        let events = FlutterEventChannel(
            name: "linphone_sdk_flutter/events", binaryMessenger: registrar.messenger
        )
        plugin.engine.onState = { [weak plugin] kind, state in
            plugin?.events?(["kind": kind, "state": state])
        }
        registrar.addMethodCallDelegate(plugin, channel: methods)
        events.setStreamHandler(plugin)
        registrar.addApplicationDelegate(plugin)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.handle(call, result: result) }
            return
        }
        do {
            let arguments = call.arguments as? [String: Any] ?? [:]
            switch call.method {
            case "prepareNativeSdk":
                result(try AppleNativeSdk.prepare(for: self))
                return
            case "register":
                try AppleNativeSdk.claimLegacy(for: self)
                try engine.register(
                    identity: try requiredString("identity", in: arguments),
                    registrar: try requiredString("registrar", in: arguments),
                    username: try requiredString("username", in: arguments),
                    password: try requiredString("password", in: arguments, trim: false),
                    transport: try requiredString("transport", in: arguments)
                )
            case "unregister":
                try AppleNativeSdk.requireLegacy(for: self)
                try engine.unregister()
            case "dial":
                try AppleNativeSdk.requireLegacy(for: self)
                try requireMicrophone()
                try engine.dial(try requiredString("uri", in: arguments))
            case "answer":
                try AppleNativeSdk.requireLegacy(for: self)
                try requireMicrophone()
                try engine.answer()
            case "hangUp":
                try AppleNativeSdk.requireLegacy(for: self)
                try engine.hangUp()
            case "mute":
                try AppleNativeSdk.requireLegacy(for: self)
                guard let muted = arguments["muted"] as? Bool else {
                    throw SipFailure("INVALID_ARGUMENT", "Missing muted flag.")
                }
                try engine.mute(muted)
            case "shutdown":
                try AppleNativeSdk.requireLegacy(for: self)
                engine.shutdown { value in
                    AppleNativeSdk.finishLegacyShutdown(for: self)
                    result(value)
                }
                return
            case "requestMicrophonePermission":
                requestMicrophone(result)
                return
            default:
                result(FlutterMethodNotImplemented)
                return
            }
            result(nil)
        } catch let error as AppleNativeSdk.Failure {
            result(FlutterError(code: error.code, message: error.message, details: nil))
        } catch let error as SipFailure {
            result(error.flutterError)
        } catch {
            // SDK exception text is not forwarded: it may expose SIP credentials or URIs.
            result(FlutterError(
                code: "SDK_ERROR", message: "Liblinphone could not complete the operation.", details: nil
            ))
        }
    }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
        -> FlutterError?
    {
        self.events = events
        if let state = engine.registrationState {
            events(["kind": "registration", "state": state])
        }
        if let state = engine.callState {
            events(["kind": "call", "state": state])
        }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        events = nil
        return nil
    }

    public func handleWillTerminate(_ notification: Notification) {
        events = nil
        engine.dispose()
        AppleNativeSdk.finishLegacyShutdown(for: self)
    }

    private func requiredString(_ key: String, in arguments: [String: Any], trim: Bool = true)
        throws -> String
    {
        guard let field = arguments[key] as? String else {
            throw SipFailure("INVALID_ARGUMENT", "Missing \(key).")
        }
        let value = trim ? field.trimmingCharacters(in: .whitespacesAndNewlines) : field
        guard !value.isEmpty, !value.utf8.contains(0) else {
            throw SipFailure("INVALID_ARGUMENT", "Invalid \(key).")
        }
        return value
    }

    private func requireMicrophone() throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw SipFailure("MIC_PERMISSION", "Grant microphone permission before calling.")
        }
    }

    private func requestMicrophone(_ result: @escaping FlutterResult) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            result(true)
        case .denied, .restricted:
            result(false)
        case .notDetermined:
            guard let reason =
                    Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
                  !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                result(FlutterError(
                    code: "MIC_CONFIGURATION",
                    message: "Add NSMicrophoneUsageDescription to the macOS app Info.plist.",
                    details: nil
                ))
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                DispatchQueue.main.async { result(allowed) }
            }
        @unknown default:
            result(false)
        }
    }
}

private struct SipFailure: Error {
    let code: String
    let message: String

    init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }

    var flutterError: FlutterError {
        FlutterError(code: code, message: message, details: nil)
    }
}

/// One account and one active audio call. The SDK runs only while a core is in use.
private final class SipEngine {
    // Liblinphone process-wide resources should have only one Flutter engine owner.
    private static weak var owner: SipEngine?
    private var core: Core?
    private var account: Account?
    private var auth: AuthInfo?
    private var delegate: CoreDelegateStub?
    private var iteration: Timer?
    private var unregisterDeadline: UInt64?
    private var shutdownDeadline: UInt64?
    private var shutdownCompletions: [FlutterResult] = []

    var onState: ((String, String) -> Void)?

    var registrationState: String? { account.map { String(describing: $0.state) } }
    var callState: String? { activeCall.map { String(describing: $0.state) } }

    private var activeCall: Call? {
        core?.calls.first { call in
            ![Call.State.End, .Released, .Error].contains(call.state)
        }
    }

    deinit {
        iteration?.invalidate()
        guard let core else { return }
        let delegate = self.delegate
        if Thread.isMainThread {
            Self.stopOnMain(core, delegate: delegate)
        } else {
            DispatchQueue.main.async { Self.stopOnMain(core, delegate: delegate) }
        }
    }

    func register(
        identity: String, registrar: String, username: String, password: String, transport: String
    ) throws {
        guard shutdownDeadline == nil else {
            throw SipFailure("SHUTDOWN_PENDING", "Wait for the SIP engine to finish shutting down.")
        }
        guard unregisterDeadline == nil else {
            throw SipFailure("UNREGISTER_PENDING", "The previous account is still unregistering.")
        }
        guard account == nil else {
            throw SipFailure("ACCOUNT_EXISTS", "Unregister the current account first.")
        }
        guard activeCall == nil else {
            throw SipFailure("CALL_ACTIVE", "End the active call first.")
        }
        let transportType: TransportType
        switch transport {
        case "udp": transportType = .Udp
        case "tcp": transportType = .Tcp
        case "tls": transportType = .Tls
        default: throw SipFailure("INVALID_ARGUMENT", "Transport must be udp, tcp or tls.")
        }

        let factory = Factory.Instance
        let identityAddress = try sipAddress(identity)
        let registrarAddress = try sipAddress(registrar)
        guard let domain = identityAddress.domain, let identityUser = identityAddress.username,
              !identityUser.isEmpty else {
            throw SipFailure("INVALID_ARGUMENT", "The SIP identity needs a username and domain.")
        }
        if (identityAddress.secure || registrarAddress.secure), transportType != .Tls {
            throw SipFailure("INVALID_ARGUMENT", "A sips: address requires TLS.")
        }
        try registrarAddress.setTransport(newValue: transportType)

        let core = try startCore()
        let params = try core.createAccountParams()
        try params.setIdentityaddress(newValue: identityAddress)
        try params.setServeraddress(newValue: registrarAddress)
        params.transport = transportType
        params.pushNotificationAllowed = false
        params.remotePushNotificationAllowed = false
        params.registerEnabled = true
        params.unregisterAtStopEnabled = true

        // The URI user identifies this credential; the Digest login can differ.
        let newAuth = try factory.createAuthInfo(
            username: identityUser, userid: username == identityUser ? nil : username,
            passwd: password, ha1: nil, realm: nil, domain: domain
        )
        let newAccount = try core.createAccount(params: params)
        account = newAccount
        auth = newAuth
        core.addAuthInfo(info: newAuth)
        do {
            try core.addAccount(account: newAccount)
        } catch {
            core.removeAuthInfo(info: newAuth)
            account = nil
            auth = nil
            throw error
        }
        core.defaultAccount = newAccount
    }

    func unregister() throws {
        guard let core, let account else { return }
        guard shutdownDeadline == nil, unregisterDeadline == nil else { return }
        guard activeCall == nil else {
            throw SipFailure("CALL_ACTIVE", "End the active call before unregistering.")
        }

        switch account.state {
        case .None, .Cleared, .Failed:
            removeAccount(from: core)
            onState?("registration", "None")
        default:
            // Keep AuthInfo available for a registrar's challenge to the unregister request.
            guard let params = account.params?.clone() else {
                throw SipFailure("SDK_ERROR", "Unable to prepare SIP unregistration.")
            }
            unregisterDeadline = Self.deadline(afterSeconds: 5)
            params.registerEnabled = false
            account.params = params
        }
    }

    func dial(_ uri: String) throws {
        guard shutdownDeadline == nil, unregisterDeadline == nil,
              let core, let account, [.Ok, .Refreshing].contains(account.state) else {
            throw SipFailure("NOT_REGISTERED", "Wait for SIP registration before placing a call.")
        }
        guard activeCall == nil else {
            throw SipFailure("CALL_ACTIVE", "End the active call first.")
        }
        let address = try sipAddress(uri)
        guard address.username?.isEmpty == false else {
            throw SipFailure("INVALID_ARGUMENT", "The call target needs a SIP username.")
        }
        let params = try audioCallParams(core: core, call: nil)
        core.micEnabled = true
        guard core.inviteAddressWithParams(addr: address, params: params) != nil else {
            throw SipFailure("SDK_REJECTED", "Liblinphone did not create the call.")
        }
    }

    func answer() throws {
        guard shutdownDeadline == nil, let core, let call = activeCall,
              [.IncomingReceived, .IncomingEarlyMedia].contains(call.state) else {
            throw SipFailure("CALL_NOT_RINGING", "There is no incoming call to answer.")
        }
        let params = try audioCallParams(core: core, call: call)
        core.micEnabled = true
        try call.acceptWithParams(params: params)
    }

    func hangUp() throws {
        guard let call = activeCall, shutdownDeadline == nil else {
            throw SipFailure("NO_CALL", "There is no call to end.")
        }
        try call.terminate()
    }

    func mute(_ muted: Bool) throws {
        guard let core, activeCall != nil, shutdownDeadline == nil else {
            throw SipFailure("NO_CALL", "There is no active call to mute.")
        }
        core.micEnabled = !muted
    }

    func shutdown(completion: @escaping FlutterResult) {
        guard let core else {
            completion(nil)
            return
        }

        shutdownCompletions.append(completion)
        guard shutdownDeadline == nil else { return }
        shutdownDeadline = Self.deadline(afterSeconds: 5)
        unregisterDeadline = nil
        // Liblinphone will unregister and terminate calls on its iteration loop.
        if core.globalState == .On {
            core.stopAsync()
        } else if core.globalState != .Shutdown {
            finishShutdown()
        }
    }

    func dispose() {
        onState = nil
        finishShutdown()
    }

    private func startCore() throws -> Core {
        if let core { return core }
        guard Self.owner == nil || Self.owner === self else {
            throw SipFailure("SDK_IN_USE", "Another Flutter engine is using the SIP SDK.")
        }

        // A nil config path avoids persisting SIP authentication settings.
        let value = try Factory.Instance.createCore(
            configPath: nil, factoryConfigPath: nil, systemContext: nil
        )
        value.autoIterateEnabled = false
        value.maxCalls = 1
        value.pushNotificationEnabled = false
        value.videoCaptureEnabled = false
        value.videoDisplayEnabled = false
        value.verifyServerCertificates(yesno: true)
        value.verifyServerCn(yesno: true)

        let observer = CoreDelegateStub(
            onCallStateChanged: { [weak self] _, _, state, _ in
                self?.onState?("call", String(describing: state))
            },
            onAccountRegistrationStateChanged: { [weak self] _, changed, state, _ in
                guard let self, self.account === changed else { return }
                self.onState?("registration", String(describing: state))
            }
        )
        value.addDelegate(delegate: observer)
        do {
            try value.start()
        } catch {
            Self.stopOnMain(value, delegate: observer)
            throw error
        }
        core = value
        Self.owner = self
        delegate = observer
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.tick() }
        iteration = timer
        RunLoop.main.add(timer, forMode: .common)
        return value
    }

    private func tick() {
        guard let core else { return }
        core.iterate()

        let time = DispatchTime.now().uptimeNanoseconds
        if let deadline = shutdownDeadline {
            if core.globalState == .Off {
                finishShutdown()
            } else if time >= deadline {
                finishShutdown(error: SipFailure(
                    "SHUTDOWN_TIMEOUT", "The engine closed locally without confirming graceful shutdown."
                ).flutterError)
            }
            return
        }

        if let deadline = unregisterDeadline {
            if time >= deadline || account?.state == .Cleared || account?.state == .Failed {
                if time >= deadline && account?.state != .Cleared {
                    onState?("registration", "Failed")
                }
                // Never remove the account from inside an SDK notification.
                removeAccount(from: core)
            }
        }
    }

    private func removeAccount(from core: Core) {
        if let account { core.removeAccount(account: account) }
        if let auth { core.removeAuthInfo(info: auth) }
        account = nil
        auth = nil
        unregisterDeadline = nil
    }

    private func finishShutdown(error: FlutterError? = nil) {
        iteration?.invalidate()
        iteration = nil
        if let core { Self.stopOnMain(core, delegate: delegate) }
        core = nil
        if Self.owner === self { Self.owner = nil }
        account = nil
        auth = nil
        delegate = nil
        unregisterDeadline = nil
        shutdownDeadline = nil
        let callbacks = shutdownCompletions
        shutdownCompletions.removeAll()
        callbacks.forEach { $0(error) }
    }

    private static func stopOnMain(_ core: Core, delegate: CoreDelegateStub?) {
        if let delegate { core.removeDelegate(delegate: delegate) }
        if core.globalState == .On || core.globalState == .Shutdown {
            core.stop()
        }
    }

    private static func deadline(afterSeconds seconds: UInt64) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds + seconds * 1_000_000_000
    }

    private func audioCallParams(core: Core, call: Call?) throws -> CallParams {
        let params = try core.createCallParams(call: call)
        params.audioEnabled = true
        params.videoEnabled = false
        params.account = account
        return params
    }

    private func sipAddress(_ value: String) throws -> Address {
        let lower = value.lowercased()
        guard lower.hasPrefix("sip:") || lower.hasPrefix("sips:"),
              let address = try? Factory.Instance.createAddress(addr: value),
              address.domain?.isEmpty == false else {
            throw SipFailure("INVALID_ARGUMENT", "Use a valid SIP or SIPS URI.")
        }
        return address
    }
}
