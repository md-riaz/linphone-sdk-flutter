import Foundation
import linphonesw

struct BridgeFailure: Error {
    let code: String
    let message: String

    init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

// Liblinphone's iOS auto-iteration and Flutter channels run on the main thread.
// Serialize core, account, and call operations there.
final class LinphoneEngine {
    var onEvent: (([String: Any]) -> Void)?
    private let controls = ManagedCallControls()
    private var core: Core?
    private var delegate: CoreDelegateStub?
    private var accounts: ManagedAccounts { controls.accounts }
    private var generation = 0

    init() {
        controls.onEvent = { [weak self] event in self?.onEvent?(event) }
    }

    func manage(_ method: String, args: [String: Any]) throws -> Any? {
        let sdk = ManagedCallControls.coreStarters.contains(method) ? try ensureCore() : core
        return try controls.handle(
            method, args: args, sdk: sdk,
            dial: { try self.startCall(uri: $0, recordPath: $1, accountId: $2, headers: $3) },
            answer: { try self.answerCall($0, recordPath: $1) })
    }

    func register(
        identity: String, registrar: String, username: String, password: String, transport: String,
        isRegisterAccount: Bool, options: ManagedAccountOptions
    ) throws -> String {
        if isRegisterAccount, accounts.registerAccount != nil {
            throw BridgeFailure("ACCOUNT_EXISTS", "Unregister the current account and wait for completion.")
        }
        let selected: TransportType
        switch transport {
        case "udp": selected = .Udp
        case "tcp": selected = .Tcp
        case "tls": selected = .Tls
        default: throw BridgeFailure("INVALID_ARGUMENT", "Unsupported SIP transport.")
        }

        let sipIdentity = try address(identity, requiresUser: true)
        guard let identityUsername = sipIdentity.username, !identityUsername.isEmpty else {
            throw BridgeFailure("INVALID_ARGUMENT", "The SIP identity must have a username.")
        }
        let proxy = try address(registrar)
        if proxy.secure && selected != .Tls {
            throw BridgeFailure("INVALID_ARGUMENT", "A SIPS registrar requires TLS transport.")
        }
        try proxy.setTransport(newValue: selected)

        let sdk = try ensureCore()
        let params = try sdk.createAccountParams()
        try options.apply(identity: sipIdentity, params: params)
        try params.setIdentityaddress(newValue: sipIdentity)
        try params.setServeraddress(newValue: proxy)
        params.registerEnabled = true
        params.pushNotificationAllowed = false
        params.remotePushNotificationAllowed = false
        params.unregisterAtStopEnabled = true

        let credentials = try Factory.Instance.createAuthInfo(
            username: identityUsername,
            userid: username == identityUsername ? nil : username,
            passwd: password,
            ha1: nil,
            realm: nil,
            domain: sipIdentity.domain
        )
        // Added accounts send calls through their registrar even to other domains.
        // The register account keeps the SDK's routing, as before. An outbound
        // proxy is the route of either.
        try options.route(params, registrar: proxy, isRegisterAccount: isRegisterAccount)
        let candidate = try sdk.createAccount(params: params)
        options.addHeaders(to: candidate)
        return try accounts.add(candidate, credentials, isRegisterAccount: isRegisterAccount, to: sdk).id
    }

    func unregister() throws {
        guard let sdk = core, let entry = accounts.registerAccount, !entry.removing else { return }
        // A call without a known account may be this account's.
        guard !sdk.calls.contains(where: { call in
            ![Call.State.End, .Released, .Error].contains(call.state)
                && [nil, entry.id].contains(controls.accountId(for: call))
        }) else {
            throw BridgeFailure("CALL_ACTIVE", "End the current call before unregistering.")
        }
        startRemoval(entry, from: sdk)
    }

    func removeAccount(_ id: String) throws {
        let entry = try accounts.require(id)
        // Also covers a removal that unregister() already started.
        entry.removalRequested = true
        guard let sdk = core, !entry.removing else { return }
        guard !controls.hasLiveCall(entry, sdk) else {
            throw BridgeFailure("ACCOUNT_IN_USE", "End the calls of this account first.")
        }
        // Without a registration to clear no SDK event reaches the app.
        var event = controls.registrationEvent(entry.account, .None)
        event["result"] = nil
        startRemoval(entry, from: sdk)
        if !entry.removing { onEvent?(event) }
    }

    private func startRemoval(_ entry: ManagedAccount, from sdk: Core) {
        let waitForNetwork = [.Ok, .Refreshing, .Progress].contains(entry.account.state)
        entry.removing = waitForNetwork
        // Keep the SIP digest credentials until the unregistration can be authenticated.
        sdk.removeAccount(account: entry.account)
        if waitForNetwork {
            accounts.keepDefault(sdk)
            let timeout = DispatchWorkItem { [weak self, weak entry] in
                guard let self, let entry else { return }
                if entry.removalRequested {
                    self.onEvent?(["kind": "registration", "state": "Failed", "accountId": entry.id])
                }
                self.accounts.forget(entry, from: self.core)
            }
            entry.removalTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: timeout)
        } else {
            accounts.forget(entry, from: sdk)
        }
    }

    func dial(uri: String) throws {
        guard core?.calls.isEmpty != false else {
            throw BridgeFailure("CALL_ACTIVE", "Use dialCall to place a separate call.")
        }
        _ = try startCall(uri: uri, recordPath: nil, accountId: nil, headers: [])
    }

    private func startCall(
        uri: String, recordPath: String?, accountId: String?, headers: [(name: String, value: String)]
    ) throws -> Call {
        let entry = try accounts.select(accountId)
        guard let sdk = core else {
            throw BridgeFailure("NOT_REGISTERED", "Wait for successful SIP registration.")
        }
        let target = try address(uri)
        let params = try audioParams(sdk, call: nil)
        params.account = entry.account
        for header in headers { params.addCustomHeader(headerName: header.name, headerValue: header.value) }
        let path = controls.recordFile(recordPath)
        params.recordFile = path
        sdk.micEnabled = true
        controls.restoreMutes(sdk)
        guard let call = sdk.inviteAddressWithParams(addr: target, params: params) else {
            throw BridgeFailure("SDK_REJECTED", "Liblinphone could not start the call.")
        }
        controls.armed(call, path)
        return call
    }

    func answer() throws {
        guard let call = core?.calls.first(where: {
            [.IncomingReceived, .IncomingEarlyMedia].contains($0.state)
        }) else {
            throw BridgeFailure("CALL_NOT_RINGING", "There is no incoming call to answer.")
        }
        try answerCall(call, recordPath: nil)
    }

    private func answerCall(_ call: Call, recordPath: String?) throws {
        guard let sdk = core, [.IncomingReceived, .IncomingEarlyMedia].contains(call.state) else {
            throw BridgeFailure("CALL_NOT_RINGING", "There is no incoming call to answer.")
        }
        let params = try audioParams(sdk, call: call)
        let path = controls.recordFile(recordPath)
        params.recordFile = path
        sdk.micEnabled = true
        controls.restoreMutes(sdk)
        try call.acceptWithParams(params: params)
        controls.armed(call, path)
    }

    func hangUp() throws {
        let (_, call) = try requireCall()
        try call.terminate()
    }

    func mute(_ muted: Bool) throws {
        let (sdk, _) = try requireCall()
        sdk.micEnabled = !muted
        controls.restoreMutes(sdk)
    }

    func currentStates() -> [[String: Any]] {
        // As before, a pending unregister() is not replayed.
        let departing = accounts.all.filter { $0.removing && !$0.removalRequested }.map(\.id)
        return controls.states(core).filter {
            $0["kind"] as? String != "registration" || !departing.contains($0["accountId"] as? String ?? "")
        }
    }

    func shutdown() {
        generation += 1
        if let sdk = core {
            if let delegate { sdk.removeDelegate(delegate: delegate) }
            controls.coreStopping()
            sdk.stop()
        }
        core = nil
        delegate = nil
        controls.reset()
    }

    private func ensureCore() throws -> Core {
        if let core { return core }
        // nil config: account credentials and SDK settings are not persisted.
        let sdk = try Factory.Instance.createCore(
            configPath: nil, factoryConfigPath: nil, systemContext: nil
        )
        let token = generation
        let onMain = { [weak self] (report: @escaping (ManagedCallControls) -> Void) in
            let handle = {
                guard let self, self.generation == token else { return }
                report(self.controls)
            }
            if Thread.isMainThread {
                handle()
            } else {
                DispatchQueue.main.async(execute: handle)
            }
        }
        let listener = CoreDelegateStub(
            onCallStateChanged: { sdk, call, state, _ in
                onMain { $0.callState(sdk, call, state) }
            },
            onTransferStateChanged: { _, call, _ in
                onMain { $0.reportCall(call) }
            },
            onConferenceStateChanged: { [weak self] sdk, conference, state in
                // A recording must close now; the mixer may be gone after this returns.
                if Thread.isMainThread, let self, self.generation == token {
                    self.controls.conferenceEnding(conference, state)
                }
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.controls.conferenceState(sdk, conference, state)
                }
            },
            onAudioDeviceChanged: { sdk, _ in
                onMain { $0.audioDeviceChanged(sdk) }
            },
            onAudioDevicesListUpdated: { _ in
                onMain { $0.audioDevicesUpdated() }
            },
            onAccountRegistrationStateChanged: { [weak self] _, changed, state, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == token else { return }
                    guard let entry = self.accounts.find(changed) else { return }
                    self.onEvent?(self.controls.registrationEvent(changed, state))
                    if entry.removing && (state == .Cleared || state == .Failed) {
                        self.accounts.forget(entry, from: self.core)
                    }
                }
            }
        )
        sdk.addDelegate(delegate: listener)
        do {
            let policy = try Factory.Instance.createVideoActivationPolicy()
            policy.automaticallyAccept = false
            policy.automaticallyInitiate = false
            sdk.videoActivationPolicy = policy
            sdk.videoCaptureEnabled = false
            sdk.videoDisplayEnabled = false
            sdk.autoIterateEnabled = true
            sdk.callkitEnabled = false
            sdk.pushNotificationEnabled = false
            controls.configure(sdk)
            try sdk.start()
            sdk.verifyServerCertificates(yesno: true)
            sdk.verifyServerCn(yesno: true)
        } catch {
            generation += 1
            sdk.removeDelegate(delegate: listener)
            sdk.stop()
            controls.coreStopped()
            throw error
        }
        core = sdk
        delegate = listener
        return sdk
    }

    private func address(_ raw: String, requiresUser: Bool = false) throws -> Address {
        let uri = raw.lowercased()
        guard uri.hasPrefix("sip:") || uri.hasPrefix("sips:"),
            let parsed = try? Factory.Instance.createAddress(addr: raw),
            parsed.isSip, let domain = parsed.domain, !domain.isEmpty,
            !requiresUser || !(parsed.username?.isEmpty ?? true)
        else {
            throw BridgeFailure("INVALID_ARGUMENT", "Use a valid SIP or SIPS URI.")
        }
        return parsed
    }

    private func audioParams(_ sdk: Core, call: Call?) throws -> CallParams {
        let params = try sdk.createCallParams(call: call)
        params.audioEnabled = true
        params.videoEnabled = false
        return params
    }

    private func requireCall() throws -> (Core, Call) {
        guard let sdk = core, let call = sdk.calls.first(
            where: { ![.End, .Released, .Error].contains($0.state) }
        ) else {
            throw BridgeFailure("NO_CALL", "There is no active call.")
        }
        return (sdk, call)
    }
}
