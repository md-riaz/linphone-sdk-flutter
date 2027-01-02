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
        plugin.engine.onEvent = { [weak plugin] event in plugin?.events?(event) }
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
            case "register", "addAccount":
                let options = try ManagedAccountOptions(arguments)
                try AppleNativeSdk.claimLegacy(for: self)
                let isRegisterAccount = call.method == "register"
                let id = try engine.register(
                    identity: try requiredString("identity", in: arguments),
                    registrar: try requiredString("registrar", in: arguments),
                    username: try requiredString("username", in: arguments),
                    password: try requiredString("password", in: arguments, trim: false),
                    transport: try requiredString("transport", in: arguments),
                    isRegisterAccount: isRegisterAccount,
                    options: options
                )
                result(isRegisterAccount ? nil : id)
                return
            case "removeAccount":
                try AppleNativeSdk.requireLegacy(for: self)
                try engine.removeAccount(try requiredString("accountId", in: arguments))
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
                result(try engine.manage(call.method, args: arguments))
                return
            }
            result(nil)
        } catch let error as AppleNativeSdk.Failure {
            result(FlutterError(code: error.code, message: error.message, details: nil))
        } catch let error as SipFailure {
            result(error.flutterError)
        } catch let error as ManagedCallFailure {
            result(FlutterError(code: error.code, message: error.message, details: nil))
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
        for state in engine.currentStates { events(state) }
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

/// The accounts and their managed calls. The SDK runs only while a Core is in use.
private final class SipEngine {
    // Liblinphone process-wide resources should have only one Flutter engine owner.
    private static weak var owner: SipEngine?
    private var core: Core?
    private var delegate: CoreDelegateStub?
    private var iteration: Timer?
    private var shutdownDeadline: UInt64?
    private var shutdownCompletions: [FlutterResult] = []

    var onEvent: (([String: Any]) -> Void)?
    private let controls = ManagedCallControls()
    private var accounts: ManagedAccounts { controls.accounts }

    var currentStates: [[String: Any]] { controls.states(core) }

    init() {
        controls.onEvent = { [weak self] event in self?.onEvent?(event) }
    }

    func manage(_ method: String, args: [String: Any]) throws -> Any? {
        guard shutdownDeadline == nil else {
            throw SipFailure("SHUTDOWN_PENDING", "Wait for the SIP engine to finish shutting down.")
        }
        let sdk = ManagedCallControls.coreStarters.contains(method) ? try startCore() : core
        return try controls.handle(
            method, args: args, sdk: sdk,
            dial: { try self.startCall($0, recordPath: $1, accountId: $2, headers: $3) },
            answer: { try self.answerCall($0, recordPath: $1) })
    }

    private var activeCall: Call? {
        core?.calls.first { call in
            ![Call.State.End, .Released, .Error].contains(call.state)
        }
    }

    deinit {
        iteration?.invalidate()
        guard let core else { return }
        let delegate = self.delegate
        let controls = self.controls
        if Thread.isMainThread {
            controls.coreStopping()
            Self.stopOnMain(core, delegate: delegate)
            controls.coreStopped()
        } else {
            DispatchQueue.main.async {
                controls.coreStopping()
                Self.stopOnMain(core, delegate: delegate)
                controls.coreStopped()
            }
        }
    }

    func register(
        identity: String, registrar: String, username: String, password: String, transport: String,
        isRegisterAccount: Bool, options: ManagedAccountOptions
    ) throws -> String {
        guard shutdownDeadline == nil else {
            throw SipFailure("SHUTDOWN_PENDING", "Wait for the SIP engine to finish shutting down.")
        }
        if isRegisterAccount {
            if let current = accounts.registerAccount {
                throw current.removing
                    ? SipFailure("UNREGISTER_PENDING", "The previous account is still unregistering.")
                    : SipFailure("ACCOUNT_EXISTS", "Unregister the current account first.")
            }
            guard activeCall == nil else {
                throw SipFailure("CALL_ACTIVE", "End the active call first.")
            }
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
        try options.apply(identity: identityAddress, params: params)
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
        // Added accounts send calls through their registrar even to other domains.
        // The register account keeps the SDK's routing, as before. An outbound
        // proxy is the route of either.
        try options.route(params, registrar: registrarAddress, isRegisterAccount: isRegisterAccount)
        let newAccount = try core.createAccount(params: params)
        options.addHeaders(to: newAccount)
        return try accounts.add(newAccount, newAuth, isRegisterAccount: isRegisterAccount, to: core).id
    }

    func unregister() throws {
        guard let entry = accounts.registerAccount, shutdownDeadline == nil, !entry.removing else {
            return
        }
        // A call without a known account may be this account's.
        guard !(core?.calls ?? []).contains(where: { call in
            ![Call.State.End, .Released, .Error].contains(call.state)
                && [nil, entry.id].contains(controls.accountId(for: call))
        }) else {
            throw SipFailure("CALL_ACTIVE", "End the active call before unregistering.")
        }
        try startRemoval(entry)
    }

    func removeAccount(_ id: String) throws {
        guard shutdownDeadline == nil else {
            throw SipFailure("SHUTDOWN_PENDING", "Wait for the SIP engine to finish shutting down.")
        }
        let entry = try accounts.require(id)
        guard !entry.removing else { return }
        guard !controls.hasLiveCall(entry, core) else {
            throw SipFailure("ACCOUNT_IN_USE", "End the calls of this account first.")
        }
        try startRemoval(entry)
    }

    private func startRemoval(_ entry: ManagedAccount) throws {
        guard let core else { return }
        switch entry.account.state {
        case .None, .Cleared, .Failed:
            var event = controls.registrationEvent(entry.account, .None)
            event["result"] = nil
            forget(entry, from: core)
            onEvent?(event)
        default:
            guard stopRegistering(entry) else {
                throw SipFailure("SDK_ERROR", "Unable to prepare SIP unregistration.")
            }
            entry.removing = true
            entry.removalDeadline = Self.deadline(afterSeconds: 5)
            accounts.keepDefault(core)
        }
    }

    // SDK 5.5.49 sends nothing while a REGISTER is unanswered and does not try again,
    // so until the state is Ok this leaves the account as it is, to be called again.
    // The account stays in the Core, with its AuthInfo for the registrar's challenge.
    private func stopRegistering(_ entry: ManagedAccount) -> Bool {
        guard entry.account.state == .Ok, entry.account.params?.registerEnabled == true else {
            return true
        }
        guard let params = entry.account.params?.clone() else { return false }
        params.registerEnabled = false
        entry.account.params = params
        return true
    }

    private func forget(_ entry: ManagedAccount, from core: Core) {
        // Unlisted first: the SDK reports another state while it removes the account.
        accounts.forget(entry, from: core)
        core.removeAccount(account: entry.account)
    }

    func dial(_ uri: String) throws {
        guard activeCall == nil else {
            throw SipFailure("CALL_ACTIVE", "Use dialCall to place a separate call.")
        }
        _ = try startCall(uri, recordPath: nil, accountId: nil, headers: [])
    }

    private func startCall(
        _ uri: String, recordPath: String?, accountId: String?, headers: [(name: String, value: String)]
    ) throws -> Call {
        guard shutdownDeadline == nil else {
            throw SipFailure("NOT_REGISTERED", "Wait for SIP registration before placing a call.")
        }
        let entry = try accounts.select(accountId)
        guard let core else {
            throw SipFailure("NOT_REGISTERED", "Wait for SIP registration before placing a call.")
        }
        let address = try sipAddress(uri)
        guard address.username?.isEmpty == false else {
            throw SipFailure("INVALID_ARGUMENT", "The call target needs a SIP username.")
        }
        let params = try audioCallParams(core: core, call: nil)
        params.account = entry.account
        for header in headers { params.addCustomHeader(headerName: header.name, headerValue: header.value) }
        let path = controls.recordFile(recordPath)
        params.recordFile = path
        core.micEnabled = true
        controls.restoreMutes(core)
        guard let call = core.inviteAddressWithParams(addr: address, params: params) else {
            throw SipFailure("SDK_REJECTED", "Liblinphone did not create the call.")
        }
        controls.armed(call, path)
        return call
    }

    func answer() throws {
        guard let call = core?.calls.first(where: {
            [.IncomingReceived, .IncomingEarlyMedia].contains($0.state)
        }) else {
            throw SipFailure("CALL_NOT_RINGING", "There is no incoming call to answer.")
        }
        try answerCall(call, recordPath: nil)
    }

    private func answerCall(_ call: Call, recordPath: String?) throws {
        guard shutdownDeadline == nil, let core,
              [.IncomingReceived, .IncomingEarlyMedia].contains(call.state) else {
            throw SipFailure("CALL_NOT_RINGING", "There is no incoming call to answer.")
        }
        let params = try audioCallParams(core: core, call: call)
        let path = controls.recordFile(recordPath)
        params.recordFile = path
        core.micEnabled = true
        controls.restoreMutes(core)
        try call.acceptWithParams(params: params)
        controls.armed(call, path)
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
        controls.restoreMutes(core)
    }

    func shutdown(completion: @escaping FlutterResult) {
        guard let core else {
            // It can be set without a Core and lasts until shutdown.
            controls.recordingDirectory = nil
            completion(nil)
            return
        }

        shutdownCompletions.append(completion)
        guard shutdownDeadline == nil else { return }
        shutdownDeadline = Self.deadline(afterSeconds: 5)
        controls.coreStopping()
        // Liblinphone will unregister and terminate calls on its iteration loop.
        if core.globalState == .On {
            core.stopAsync()
        } else if core.globalState != .Shutdown {
            finishShutdown()
        }
    }

    func dispose() {
        onEvent = nil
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
        controls.configure(value)
        value.pushNotificationEnabled = false
        value.videoCaptureEnabled = false
        value.videoDisplayEnabled = false
        value.verifyServerCertificates(yesno: true)
        value.verifyServerCn(yesno: true)

        let observer = CoreDelegateStub(
            onCallStateChanged: { [weak self] sdk, call, state, _ in
                self?.controls.callState(sdk, call, state)
            },
            onTransferStateChanged: { [weak self] _, call, _ in
                self?.controls.reportCall(call)
            },
            onConferenceStateChanged: { [weak self] sdk, conference, state in
                self?.controls.conferenceState(sdk, conference, state)
            },
            onAudioDeviceChanged: { [weak self] sdk, _ in
                self?.controls.audioDeviceChanged(sdk)
            },
            onAudioDevicesListUpdated: { [weak self] _ in
                self?.controls.audioDevicesUpdated()
            },
            onAccountRegistrationStateChanged: { [weak self] _, changed, state, _ in
                guard let self, self.accounts.find(changed) != nil else { return }
                self.onEvent?(self.controls.registrationEvent(changed, state))
            }
        )
        value.addDelegate(delegate: observer)
        do {
            try value.start()
        } catch {
            Self.stopOnMain(value, delegate: observer)
            controls.coreStopped()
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

        for entry in accounts.all {
            guard let deadline = entry.removalDeadline else { continue }
            _ = stopRegistering(entry)
            let state = entry.account.state
            if time >= deadline || state == .Cleared || state == .Failed {
                if time >= deadline && state != .Cleared {
                    onEvent?(["kind": "registration", "state": "Failed", "accountId": entry.id])
                }
                // Never remove the account from inside an SDK notification.
                forget(entry, from: core)
            }
        }
    }

    private func finishShutdown(error: FlutterError? = nil) {
        iteration?.invalidate()
        iteration = nil
        controls.coreStopping()
        if let core { Self.stopOnMain(core, delegate: delegate) }
        core = nil
        if Self.owner === self { Self.owner = nil }
        delegate = nil
        shutdownDeadline = nil
        controls.reset()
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
