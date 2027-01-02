// Keep these shared Apple controls in sync in the two federated packages.
import Foundation
import linphonesw

struct ManagedCallFailure: Error {
    let code: String
    let message: String

    init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

// The optional settings of register and addAccount.
struct ManagedAccountOptions {
    private let displayName: String?
    private let expires: Int?
    private let proxy: String?
    private let headers: [(name: String, value: String)]

    init(_ args: [String: Any]) throws {
        var name: String?
        if let value = args["displayName"], !(value is NSNull) {
            guard let text = value as? String, !text.utf8.contains(0) else {
                throw ManagedCallFailure("INVALID_ARGUMENT", "Missing or invalid displayName.")
            }
            name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        displayName = name?.isEmpty == false ? name : nil
        var seconds: Int?
        if let value = args["expirySeconds"], !(value is NSNull) {
            guard let number = value as? Int, number >= 1, number <= Int(Int32.max) else {
                throw ManagedCallFailure("INVALID_ARGUMENT", "Missing or invalid expirySeconds.")
            }
            seconds = number
        }
        expires = seconds
        proxy = try Self.outboundProxy(args)
        headers = try managedHeaders(args)
    }

    private static func outboundProxy(_ args: [String: Any]) throws -> String? {
        guard let value = args["outboundProxy"], !(value is NSNull) else { return nil }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
            .union(CharacterSet(charactersIn: "<>"))
        guard let uri = value as? String, uri.rangeOfCharacter(from: forbidden) == nil,
              uri.lowercased().hasPrefix("sip:") || uri.lowercased().hasPrefix("sips:"),
              let address = try? Factory.Instance.createAddress(addr: uri),
              address.isSip, address.domain?.isEmpty == false else {
            throw ManagedCallFailure("INVALID_ARGUMENT", "Missing or invalid outboundProxy.")
        }
        return uri
    }

    // Call before the params take the identity: they keep a copy of it.
    func apply(identity: Address, params: AccountParams) throws {
        if let displayName { try identity.setDisplayname(newValue: displayName) }
        if let expires { params.expires = expires }
    }

    // The account's route: the outbound proxy, or else the registrar of an added
    // account. The registrar already has the account's transport. Call after the
    // server address is set: the SDK sends REGISTER there and ignores routes for
    // it, so a proxy takes that place too. The request still names the identity's
    // domain.
    func route(_ params: AccountParams, registrar: Address, isRegisterAccount: Bool) throws {
        guard let proxy else {
            if !isRegisterAccount { try params.setRoutesaddresses(newValue: [registrar]) }
            return
        }
        let address = try Factory.Instance.createAddress(addr: proxy)
        guard !address.secure || registrar.transport == .Tls else {
            throw ManagedCallFailure("INVALID_ARGUMENT", "A SIPS outbound proxy requires TLS transport.")
        }
        // Without this a URI that names no transport would be reached over UDP.
        if !proxy.lowercased().contains(";transport=") {
            try address.setTransport(newValue: registrar.transport)
        }
        guard registrar.transport != .Tls || address.secure || address.transport == .Tls else {
            throw ManagedCallFailure("INVALID_ARGUMENT", "A TLS account requires a TLS outbound proxy.")
        }
        try params.setServeraddress(newValue: address)
        try params.setRoutesaddresses(newValue: [address])
    }

    // Call before the Core gets the account, so that its first REGISTER has them.
    func addHeaders(to account: Account) {
        for header in headers { account.addCustomHeader(headerName: header.name, headerValue: header.value) }
    }
}

// Headers that the SIP stack writes itself, with their compact forms.
private let stackHeaders: Set<String> = [
    "from", "to", "via", "contact", "call-id", "cseq", "route", "record-route", "max-forwards",
    "authorization", "proxy-authorization", "content-length", "content-type", "expires", "allow",
    "supported", "require", "f", "t", "v", "m", "i", "l", "c", "k",
]

// A header name as RFC 3261 writes a token.
private func isHeaderName(_ name: String) -> Bool {
    !name.isEmpty && name.unicodeScalars.allSatisfy {
        $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-.!%*_+`'~".unicodeScalars.contains($0))
    }
}

// The "headers" argument of register, addAccount and dialCall.
private func managedHeaders(_ args: [String: Any]) throws -> [(name: String, value: String)] {
    guard let value = args["headers"], !(value is NSNull) else { return [] }
    let invalid = ManagedCallFailure("INVALID_ARGUMENT", "Missing or invalid headers.")
    guard let headers = value as? [String: String] else { throw invalid }
    return try headers.sorted { $0.key < $1.key }.map { name, value in
        guard isHeaderName(name), !stackHeaders.contains(name.lowercased()),
              !value.unicodeScalars.contains(where: { "\r\n\0".unicodeScalars.contains($0) }) else {
            throw invalid
        }
        return (name, value)
    }
}

// Takes digest credentials and SRTP keys out of an SDK log entry.
func redactedSipLog(_ text: String) -> String {
    let pattern = "((?:proxy-)?authorization[ \\t]*:)[^\\r\\n]*(?:\\r?\\n[ \\t]+[^\\r\\n]*)*|(a=crypto:|inline:)[^\\r\\n]*"
    guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
        return ""
    }
    return expression.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1$2 <removed>")
}

// Reads the SDK's log lines: counts audio faults that the SDK reports only as text,
// and hands the lines to the app while it has asked for logs. The counts keep
// numbers, never text.
//
// It adds a bctoolbox handler of its own: setting a LoggingService callback in 5.5.49
// also turns off the SDK's console output. Linphone's Swift module does not promise
// these C functions, so look them up; without them the fault values stay unknown.
private final class SdkFaults {
    static let shared = SdkFaults()

    // Every Apple ABI passes a va_list as one pointer. Swift does not accept its own
    // CVaListPointer in a C function type, so vsnprintf is looked up as well.
    private typealias Arguments = UnsafeMutableRawPointer
    private typealias Callback = @convention(c) (
        UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UInt32, UnsafePointer<CChar>?, Arguments?
    ) -> Void
    private typealias GetMask = @convention(c) (UnsafePointer<CChar>?) -> UInt32
    private typealias SetMask = @convention(c) (UnsafePointer<CChar>?, CInt) -> Void
    private typealias Output = @convention(c) (UnsafePointer<CChar>?, UInt32, UnsafePointer<CChar>?, Arguments?) -> Void
    private typealias SetOutput = @convention(c) (Output) -> Void
    private typealias Handlers = @convention(c) () -> OpaquePointer?
    private typealias Item = @convention(c) (OpaquePointer) -> UnsafeMutableRawPointer?
    private typealias Format = @convention(c) (
        UnsafeMutablePointer<CChar>, Int, UnsafePointer<CChar>, Arguments?
    ) -> CInt
    private typealias Destroy = @convention(c) (OpaquePointer?) -> Void
    private typealias Create = @convention(c) (Callback, Destroy, UnsafeMutableRawPointer?) -> OpaquePointer?
    private typealias Register = @convention(c) (OpaquePointer) -> Void
    private typealias LevelEnabled = @convention(c) (UnsafePointer<CChar>, UInt32) -> CInt

    private struct Sdk {
        let handler: OpaquePointer
        let add: Register
        let remove: Register
        let levelEnabled: LevelEnabled
        let print: Format
        let getMask: GetMask
        let setMask: SetMask
        let setOutput: SetOutput
        let handlers: Handlers
        let listData: Item
        let userData: Item
        // The SDK's own console output.
        let output: UnsafeMutableRawPointer
    }

    // The log domains of the SDK's own level setting. Nil stands for all others.
    private static let domains: [String?] = [
        nil, "bctbx", "belle-sip", "ortp", "mediastreamer", "bzrtp", "tunnel", "lime", "liblinphone",
    ]
    private static let levelMasks: [String: UInt32] = ["error": 48, "warning": 56, "info": 60, "debug": 63]

    // Lines come from any thread. The lock is held only to add up numbers and to
    // queue entries.
    private let lock = NSLock()
    private var values = SdkFaults.none
    private let sdk: Sdk?
    // Controls of the running Cores. Every engine in the process shares the handler.
    private var listeners: Set<ObjectIdentifier> = []
    private var listening = false
    // Who asked for logs, and what each domain's mask was before.
    private var logOwner: ObjectIdentifier?
    private var savedMasks: [String?: UInt32] = [:]
    // Set while the console keeps to the levels it had before the logs went on.
    private var consoleMask: UInt32?
    // Behind the lock: the levels the app asked for, and the entries it has not got yet.
    private var logMask: UInt32 = 0
    private var entries: [[String: Any]] = []
    private var dropped = 0
    private var flushing = false
    private var deliver: (([String: Any]) -> Void)?

    private static let none = ["mixerCuts": 0, "mixerCutMs": 0, "jitterBufferResets": 0, "worstTickerDelayMs": 0]
    private static let warning: UInt32 = 1 << 3
    private static let error: UInt32 = 1 << 4

    private init() {
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(dlopen(nil, RTLD_NOW), name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = symbol("bctbx_create_log_handler", as: Create.self),
              let add = symbol("bctbx_add_log_handler", as: Register.self),
              let remove = symbol("bctbx_remove_log_handler", as: Register.self),
              let levelEnabled = symbol("bctbx_log_level_enabled", as: LevelEnabled.self),
              let print = symbol("vsnprintf", as: Format.self),
              let getMask = symbol("bctbx_get_log_level_mask", as: GetMask.self),
              let setMask = symbol("bctbx_set_log_level_mask", as: SetMask.self),
              let setOutput = symbol("bctbx_set_log_handler", as: SetOutput.self),
              let handlers = symbol("bctbx_get_log_handlers", as: Handlers.self),
              let listData = symbol("bctbx_list_get_data", as: Item.self),
              let userData = symbol("bctbx_log_handler_get_user_data", as: Item.self),
              let output = dlsym(dlopen(nil, RTLD_NOW), "bctbx_logv_out"),
              // One handler for the process, so there is nothing to free.
              let handler = create({ _, domain, level, format, arguments in
                  if let format { SdkFaults.shared.read(domain, level, format, arguments) }
              }, { _ in }, nil) else {
            sdk = nil
            return
        }
        sdk = Sdk(
            handler: handler, add: add, remove: remove, levelEnabled: levelEnabled, print: print,
            getMask: getMask, setMask: setMask, setOutput: setOutput, handlers: handlers,
            listData: listData, userData: userData, output: output)
    }

    // The SDK's handler list has no lock: change it only while no media runs.
    func listen(_ enabled: Bool, for owner: AnyObject) {
        if enabled {
            listeners.insert(ObjectIdentifier(owner))
        } else {
            listeners.remove(ObjectIdentifier(owner))
            if logOwner == ObjectIdentifier(owner) { stopLogs() }
        }
        guard let sdk, listening == listeners.isEmpty else { return }
        listening.toggle()
        if listening { sdk.add(sdk.handler) } else { sdk.remove(sdk.handler) }
    }

    var canLog: Bool { sdk != nil }

    // A level only ever adds to what the SDK already logs, so the fault counts and
    // the SDK's own output lose nothing. Call on the platform thread.
    func logs(_ level: String?, for owner: AnyObject, to receive: @escaping ([String: Any]) -> Void) throws {
        var mask: UInt32 = 0
        if let level {
            guard let known = Self.levelMasks[level] else {
                throw ManagedCallFailure("INVALID_ARGUMENT", "Missing or invalid level.")
            }
            mask = known
        }
        guard let sdk else { throw ManagedCallFailure("UNSUPPORTED", "SDK logs are not available.") }
        if mask == 0 {
            stopLogs()
            return
        }
        logOwner = ObjectIdentifier(owner)
        // All are read first: a domain without its own mask follows the default.
        if savedMasks.isEmpty {
            for domain in Self.domains { savedMasks[domain] = Self.named(domain, sdk.getMask) }
        }
        quietConsole(sdk)
        for (domain, before) in savedMasks {
            Self.named(domain) { sdk.setMask($0, CInt(before | mask)) }
        }
        lock.lock()
        defer { lock.unlock() }
        logMask = mask
        deliver = receive
    }

    private static func named<T>(_ domain: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
        guard let domain else { return body(nil) }
        return domain.withCString { body($0) }
    }

    // The SDK's console output would print the added levels, with their secrets.
    // An app that installed its own output function keeps it, as that one cannot
    // be put back.
    private func quietConsole(_ sdk: Sdk) {
        guard consoleMask == nil, let first = sdk.handlers(), let handler = sdk.listData(first),
              sdk.userData(OpaquePointer(handler)) == sdk.output else { return }
        consoleMask = sdk.getMask(nil)
        sdk.setOutput { domain, level, format, arguments in
            guard let mask = SdkFaults.shared.consoleMask, mask & level != 0,
                  let output = SdkFaults.shared.sdk?.output else { return }
            unsafeBitCast(output, to: Output.self)(domain, level, format, arguments)
        }
    }

    private func stopLogs() {
        if let sdk {
            if consoleMask != nil { sdk.setOutput(unsafeBitCast(sdk.output, to: Output.self)) }
            for (domain, mask) in savedMasks {
                Self.named(domain) { sdk.setMask($0, CInt(mask)) }
            }
        }
        consoleMask = nil
        savedMasks.removeAll()
        logOwner = nil
        lock.lock()
        defer { lock.unlock() }
        logMask = 0
        deliver = nil
        entries.removeAll()
        dropped = 0
    }

    func restart() {
        lock.lock()
        defer { lock.unlock() }
        values = Self.none
    }

    // Nil when the process's log level hides the messages.
    var counts: [String: Int]? {
        guard let sdk, listening, sdk.levelEnabled("mediastreamer", Self.warning) != 0,
              sdk.levelEnabled("ortp", Self.error) != 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    // Nothing here may log: this runs inside the SDK's log call. The arguments can
    // be read only once, so the line is formatted at most once.
    private func read(
        _ domain: UnsafePointer<CChar>?, _ level: UInt32, _ format: UnsafePointer<CChar>,
        _ arguments: Arguments?
    ) {
        lock.lock()
        let wanted = logMask & level != 0
        lock.unlock()
        var formatted: String?
        func line() -> String {
            if let formatted { return formatted }
            var text = [CChar](repeating: 0, count: wanted ? 16384 : 200)
            _ = sdk?.print(&text, text.count, format, arguments)
            let value = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            formatted = value
            return value
        }
        if wanted { queue(domain.map { String(cString: $0) }, level, line()) }
        // Texts from audiomixer.c, jitterctl.c and msticker.c.
        if strstr(format, "Too much data in channel ") != nil {
            add(["mixerCuts": 1, "mixerCutMs": number(after: ", ", line())])
        } else if strstr(format, "Jitter buffer stays unconverged") != nil {
            add(["jitterBufferResets": 1])
        } else if strstr(format, "We are late of ") != nil {
            let delay = number(after: "We are late of ", line())
            lock.lock()
            defer { lock.unlock() }
            values["worstTickerDelayMs"] = max(values["worstTickerDelayMs"] ?? 0, delay)
        }
    }

    // Keeps the newest 1000 waiting entries and hands them over on the platform thread.
    private func queue(_ domain: String?, _ level: UInt32, _ message: String) {
        var entry = Self.entry(level >= Self.error ? "error" : level >= Self.warning ? "warning"
            : level >= 4 ? "info" : "debug", redactedSipLog(message))
        if let domain, !domain.isEmpty { entry["domain"] = domain }
        lock.lock()
        defer { lock.unlock() }
        guard logMask != 0 else { return }
        entries.append(entry)
        if entries.count > 1000 {
            entries.removeFirst()
            dropped += 1
        }
        guard !flushing else { return }
        flushing = true
        DispatchQueue.main.async { self.flush() }
    }

    private func flush() {
        lock.lock()
        var batch = entries
        let lost = dropped
        let receive = deliver
        entries.removeAll()
        dropped = 0
        flushing = false
        lock.unlock()
        if lost > 0 { batch.insert(Self.entry("warning", "\(lost) log entries were dropped."), at: 0) }
        batch.forEach { receive?($0) }
    }

    private static func entry(_ level: String, _ message: String) -> [String: Any] {
        ["type": "log", "level": level, "message": message,
         "timeMs": Int(Date().timeIntervalSince1970 * 1000)]
    }

    private func add(_ faults: [String: Int]) {
        lock.lock()
        defer { lock.unlock() }
        values.merge(faults, uniquingKeysWith: +)
    }

    private func number(after marker: String, _ line: String) -> Int {
        guard let start = line.range(of: marker)?.upperBound else { return 0 }
        return Int(line[start...].prefix { $0.isNumber }) ?? 0
    }
}

// One SIP account of the running Core.
final class ManagedAccount {
    let id = UUID().uuidString
    let account: Account
    // The account of register() and unregister().
    let isRegisterAccount: Bool
    fileprivate let username: String
    fileprivate let domain: String
    // Set from the removal request until the account is gone.
    var removing = false
    // When a removal stops waiting for the server: macOS polls, iOS schedules.
    var removalDeadline: UInt64?
    var removalTimeout: DispatchWorkItem?
    // iOS: removeAccount asked, so the app is told how the removal ends.
    var removalRequested = false

    fileprivate init(_ account: Account, _ auth: AuthInfo, isRegisterAccount: Bool) {
        self.account = account
        self.isRegisterAccount = isRegisterAccount
        username = auth.username ?? ""
        domain = (auth.domain ?? "").lowercased()
    }
}

// The accounts in the order added. The engine decides how one unregisters.
final class ManagedAccounts {
    private(set) var all: [ManagedAccount] = []

    var registerAccount: ManagedAccount? { all.first { $0.isRegisterAccount } }

    func find(_ account: Account?) -> ManagedAccount? {
        guard let pointer = account?.getCobject else { return nil }
        return all.first { $0.account.getCobject == pointer }
    }

    func require(_ id: String) throws -> ManagedAccount {
        guard let entry = all.first(where: { $0.id == id }) else {
            throw ManagedCallFailure("NOT_FOUND", "Unknown or removed account id.")
        }
        return entry
    }

    // The account for an outgoing call. There is no silent choice between several.
    func select(_ id: String?) throws -> ManagedAccount {
        let usable = try id.map { [try require($0)] } ?? all.filter { !$0.removing }
        guard usable.count < 2 else {
            throw ManagedCallFailure("ACCOUNT_REQUIRED", "Choose the account to call from.")
        }
        guard let entry = usable.first, !entry.removing,
              [.Ok, .Refreshing].contains(entry.account.state) else {
            throw ManagedCallFailure("NOT_REGISTERED", "Wait for SIP registration before placing a call.")
        }
        return entry
    }

    func refresh(_ id: String?) throws {
        let entries = try id.map { [try require($0)] } ?? all
        let usable = entries.filter { !$0.removing }
        guard !usable.isEmpty else {
            throw ManagedCallFailure("NOT_REGISTERED", "Register the SIP account first.")
        }
        for entry in usable { entry.account.refreshRegister() }
    }

    // The auth info holds the identity's user and domain. Nothing stays on failure.
    func add(_ account: Account, _ auth: AuthInfo, isRegisterAccount: Bool, to sdk: Core) throws
        -> ManagedAccount
    {
        let entry = ManagedAccount(account, auth, isRegisterAccount: isRegisterAccount)
        if let other = all.first(where: { $0.username == entry.username && $0.domain == entry.domain }) {
            throw other.removing
                ? ManagedCallFailure("UNREGISTER_PENDING", "The previous account is still unregistering.")
                : ManagedCallFailure("ACCOUNT_EXISTS", "This SIP identity is already added.")
        }
        sdk.addAuthInfo(info: auth)
        // Listed before addAccount to recognize state callbacks from inside it.
        all.append(entry)
        do {
            try sdk.addAccount(account: account)
        } catch {
            all.removeAll { $0 === entry }
            removeCredentials(entry, from: sdk)
            throw error
        }
        if isRegisterAccount { sdk.defaultAccount = account }
        keepDefault(sdk)
        return entry
    }

    // Call when the account no longer needs its credentials.
    func forget(_ entry: ManagedAccount, from sdk: Core?) {
        entry.removalTimeout?.cancel()
        all.removeAll { $0 === entry }
        guard let sdk else { return }
        removeCredentials(entry, from: sdk)
        keepDefault(sdk)
    }

    // SDK 5.5.49 crashes when it creates a conference without a default account.
    func keepDefault(_ sdk: Core) {
        let current = find(sdk.defaultAccount)
        if current == nil || current?.removing == true,
           let next = all.first(where: { !$0.removing }) {
            sdk.defaultAccount = next.account
        }
    }

    func removeAll() {
        all.forEach { $0.removalTimeout?.cancel() }
        all.removeAll()
    }

    // The Core stores a copy of an added auth info, so remove what it lists.
    private func removeCredentials(_ entry: ManagedAccount, from sdk: Core) {
        for auth in sdk.authInfoList
        where auth.username == entry.username && auth.domain?.lowercased() == entry.domain {
            sdk.removeAuthInfo(info: auth)
        }
    }
}

// The adapter owns this object and calls it only on the Liblinphone main loop.
final class ManagedCallControls {
    static let methods: Set<String> = [
        "getManagedCapabilities", "getCalls", "dialCall", "answerCall", "rejectCall",
        "hangUpCall", "holdCall", "resumeCall", "sendDtmf", "setDoNotDisturb",
        "startRecording", "stopRecording", "createConference", "addConferenceCall",
        "removeConferenceCall", "leaveConference", "rejoinConference", "getConference",
        "endConference", "getAudioDevices", "setAudioDevices",
        "transferCall", "transferCallToCall",
        "startConferenceRecording", "stopConferenceRecording", "getConferenceStatistics",
        "getCallStatistics", "getAudioCodecs", "setAudioCodecs", "setNatPolicy", "setMicrophoneGain",
        "setRingtone", "setRingerDevice", "setConferenceMicrophoneMuted", "getConferenceAudioSummary",
        "startPlayback", "stopPlayback", "isPlaybackActive", "setUserAgent", "refreshRegistration",
        "getAccounts", "setRecordingDirectory", "takeEndedCalls", "setIncomingCallTimeout",
        "setCallMicrophoneMuted", "setCallSpeakerMuted", "setLogLevel", "setMediaEncryption",
        "getCallHeader", "setAudioProcessing", "setSpeakerGain", "setDtmfMode", "setTlsPolicy",
        // Android only. handle() answers UNSUPPORTED.
        "startForegroundService", "stopForegroundService", "isForegroundServiceRunning",
        "requestNotificationPermission", "canUseFullScreenIntent", "openFullScreenIntentSettings",
    ]

    // These work without an account, so the adapter starts the Core for them.
    static let coreStarters: Set<String> = {
        var names: Set<String> = [
            "getAudioCodecs", "setAudioCodecs", "setNatPolicy", "setMicrophoneGain", "setRingtone",
            "startPlayback", "setUserAgent", "setIncomingCallTimeout", "setLogLevel",
            "setMediaEncryption", "setAudioProcessing", "setSpeakerGain", "setDtmfMode", "setTlsPolicy",
        ]
        #if os(macOS)
        names.insert("setRingerDevice")
        #endif
        return names
    }()

    private struct ConferenceSnapshot: Equatable {
        let id: String
        let state: String
        let joined: Bool
        let callIds: [String]
        let microphoneMuted: Bool
        let speakingCallIds: [String]
        let localSpeaking: Bool

        var wire: [String: Any] {
            ["id": id, "state": state, "joined": joined, "callIds": callIds,
             "microphoneMuted": microphoneMuted, "speakingCallIds": speakingCallIds,
             "localSpeaking": localSpeaking]
        }
    }

    // Who speaks, judged from audio levels: the SDK's own flag depends on a remote
    // mixer. Sampled every 200 ms: one sample above -35 dBm0 starts it, three in a
    // row below end it.
    private struct Speakers {
        // Samples below the level since the last one above it.
        private var quiet: [String: Int] = [:]
        private var samples = 0

        mutating func sample(_ levels: [String: Float]) {
            var next: [String: Int] = [:]
            for (id, level) in levels {
                if level > -35 {
                    next[id] = 0
                } else if let count = quiet[id], count < 2 {
                    next[id] = count + 1
                }
            }
            quiet = next
            samples += 1
        }

        // True every fifth sample, that is once a second.
        var everySecond: Bool { samples % 5 == 0 }

        func contains(_ id: String) -> Bool { quiet[id] != nil }
    }

    private struct ConferenceAudio {
        let id: String
        var callIds: Set<String> = []
        private let started = ProcessInfo.processInfo.systemUptime
        private var worst: [String: Double] = [:]
        private var faults: [String: Int]?
        private var endedAfterMs: Int?

        private static let worstKeys = [
            "lossPercent": "worstLossPercent", "latePercent": "worstLatePercent",
            "remoteLossPercent": "worstRemoteLossPercent", "roundTripMs": "worstRoundTripMs",
            "jitterBufferMs": "worstJitterBufferMs",
        ]

        init(id: String) {
            self.id = id
            SdkFaults.shared.restart()
            faults = SdkFaults.shared.counts
        }

        mutating func sample(_ legs: [[String: Any]]) {
            guard endedAfterMs == nil else { return }
            for leg in legs {
                for (key, name) in Self.worstKeys {
                    if let value = leg[key] as? Double { worst[name] = max(worst[name] ?? value, value) }
                }
            }
            // Messages hidden for a while are missing in the sums, so stay unknown.
            if faults != nil { faults = SdkFaults.shared.counts }
        }

        mutating func end() {
            guard endedAfterMs == nil else { return }
            sample([])
            endedAfterMs = elapsedMs
        }

        private var elapsedMs: Int { Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }

        var wire: [String: Any] {
            var values: [String: Any] = worst
            faults?.forEach { values[$0.key] = $0.value }
            values["conferenceId"] = id
            values["durationMs"] = endedAfterMs ?? elapsedMs
            values["legCount"] = callIds.count
            return values
        }
    }

    var onEvent: (([String: Any]) -> Void)?
    let accounts = ManagedAccounts()
    private var ids: [OpaquePointer: String] = [:]
    private var deferredDeclines: Set<OpaquePointer> = []
    // Those that could not be declined. The app hears of them, so their end is listed.
    private var failedDeclines: Set<OpaquePointer> = []
    private var recordingPaths: [String: String] = [:]
    private var recordingCalls: Set<String> = []
    // Calls for which a recording was started, also one that has stopped.
    private var recordedCalls: Set<String> = []
    // Set by the app until shutdown. Every call without its own path is armed in it.
    var recordingDirectory: String?
    // Oldest first, until the app takes them.
    private var endedCalls: [[String: Any]] = []
    // Calls that the app muted one by one. The SDK's own flag is not enough: it reads
    // as unmuted while a call has no audio stream, and conferences change it.
    private var mutedCalls: Set<String> = []
    // Calls that the app does not want to hear. A new gain writes over the SDK's mute.
    private var mutedSpeakers: Set<String> = []
    // The user of the TURN server's auth info.
    // The root certificates before setTlsPolicy first changed them.
    private var defaultRootCa: String??
    private var speakers = Speakers()
    private var conference: (id: String, value: Conference)?
    private var reportedConference: ConferenceSnapshot?
    // Set only while the mixer of the current conference records.
    private var conferenceRecordingPath: String?
    // The running conference, or the last one.
    private var conferenceAudio: ConferenceAudio?
    private var conferenceSampler: Timer?
    private var player: Player?
    private var playbackEndTimer: Timer?
    private var customRingtone = false
    private var sdkRingtone: String?
    private var doNotDisturb = false
    private var deviceEventPending = false
    private var eventGeneration = 0

    private static let endingStates: [Call.State] = [.End, .Error, .Released]
    private static let incomingStates: [Call.State] = [.IncomingReceived, .IncomingEarlyMedia]
    private static let mergeableStates: [Call.State] = [.StreamsRunning, .Paused, .PausedByRemote]
    private static let localHoldStates: [Call.State] = [.Pausing, .Paused, .Resuming]
    private static let negotiatedStates: [Call.State] = localHoldStates + [
        .OutgoingEarlyMedia, .IncomingEarlyMedia, .Connected, .StreamsRunning, .PausedByRemote,
        .Updating, .UpdatedByRemote,
    ]

    func configure(_ sdk: Core) {
        SdkFaults.shared.listen(true, for: self)
        // With the default "rls", two swapped first packets after a stream (re)start
        // raise the jitter buffer to its 500 ms limit (reproduced with 5.5.49), and
        // the mixer then drops about half a second of speech.
        sdk.config?.setString(section: "rtp", key: "jitter_buffer_algorithm", value: "basic")
        sdk.maxCalls = 8
        sdk.echoCancellerFilterName = Self.standaloneEchoCanceller
        applyDnd(sdk)
    }

    // Call before stopping the Core: its mixer and player must close first.
    func coreStopping() {
        finishConferenceRecording()
        stopPlayback()
    }

    func coreStopped() {
        SdkFaults.shared.listen(false, for: self)
    }

    func reset() {
        eventGeneration += 1
        accounts.removeAll()
        coreStopped()
        conferenceSampler?.invalidate()
        conferenceSampler = nil
        conferenceAudio = nil
        customRingtone = false
        sdkRingtone = nil
        deviceEventPending = false
        ids.removeAll()
        deferredDeclines.removeAll()
        failedDeclines.removeAll()
        recordingPaths.removeAll()
        recordingCalls.removeAll()
        recordedCalls.removeAll()
        recordingDirectory = nil
        endedCalls.removeAll()
        mutedCalls.removeAll()
        mutedSpeakers.removeAll()
        defaultRootCa = nil
        speakers = Speakers()
        conference = nil
        reportedConference = nil
        conferenceRecordingPath = nil
        doNotDisturb = false
    }

    func callState(_ sdk: Core, _ call: Call, _ state: Call.State) {
        guard let pointer = call.getCobject, let id = try? identify(call) else { return }
        if Self.incomingStates.contains(state), doNotDisturb, call.dir == .Incoming {
            // Stop local ringing and suppress the incoming UI event. Defer the
            // SIP action until after Liblinphone's current callback returns.
            sdk.stopRinging()
            if deferredDeclines.insert(pointer).inserted {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ids[pointer] == id,
                          Self.incomingStates.contains(call.state) else { return }
                    do {
                        try call.decline(reason: .Busy)
                    } catch {
                        // The call is now visible, so it ends playback like any other.
                        self.failedDeclines.insert(pointer)
                        self.stopPlayback()
                        self.onEvent?(self.callEvent(id: id, state: "DndDeclineFailed", call: call))
                    }
                }
            }
            return
        }
        // The SDK reports the state before it rings or starts the media.
        if !Self.endingStates.contains(state) {
            stopPlayback()
            // Muting a conference also mutes its calls, and that outlasts the conference.
            // Only a mute that the app asked for this call stays.
            if call.conference == nil {
                let muted = mutedCalls.contains(id)
                if call.microphoneMuted != muted { call.microphoneMuted = muted }
                if mutedSpeakers.contains(id) { call.speakerMuted = true }
            }
        }
        // Listed before the event, so that the app can take it from its handler.
        if [.End, .Error].contains(state),
           !deferredDeclines.contains(pointer) || failedDeclines.contains(pointer) {
            addEndedCall(call, id: id, state: state)
        }
        if Self.endingStates.contains(state) {
            if recordingCalls.remove(id) != nil {
                let path = recordingPaths[id]
                let token = eventGeneration
                // Native media teardown owns the recorder here. Inspect the
                // file after returning from the SDK notification.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.eventGeneration == token else { return }
                    let saved = path.map(self.isWaveFile) ?? false
                    self.onEvent?(["kind": "recording", "state": saved ? "Stopped" : "Failed", "callId": id])
                }
            }
            recordingPaths.removeValue(forKey: id)
            recordedCalls.remove(id)
            mutedCalls.remove(id)
            mutedSpeakers.remove(id)
        }
        onEvent?(callEvent(id: id, state: String(describing: state), call: call))
        if state == .Released {
            ids.removeValue(forKey: pointer)
            deferredDeclines.remove(pointer)
            failedDeclines.remove(pointer)
        }
        if conference != nil {
            // Another call can take the audio and leave the mixer. The SDK updates
            // conference membership and the joined flag around this callback.
            let token = eventGeneration
            DispatchQueue.main.async { [weak self, weak sdk] in
                guard let self, let sdk, self.eventGeneration == token else { return }
                self.syncConference(sdk)
            }
        }
    }

    private func addEndedCall(_ call: Call, id: String, state: Call.State) {
        var entry = addressing(call)
        entry["id"] = id
        entry["direction"] = call.dir == .Incoming ? "incoming" : "outgoing"
        entry["accountId"] = accountId(for: call)
        // The SDK completes the call log before it reports End or Error.
        let log = call.callLog
        entry["startedAtMs"] = Int(log?.startDate ?? time(nil)) * 1000
        entry["durationMs"] = (log?.duration ?? 0) * 1000
        let values = details(call, state: state)
        entry["outcome"] = values["outcome"]
        entry["result"] = values["result"]
        if recordedCalls.contains(id) { entry["recordFilePath"] = recordingPaths[id] }
        endedCalls.append(entry)
        if endedCalls.count > 100 { endedCalls.removeFirst() }
    }

    // The path for a call's params: the app's own, or a new one in the recording
    // directory. An unusable directory leaves the call unarmed.
    func recordFile(_ explicit: String?) -> String? {
        if let explicit { return explicit }
        guard let directory = recordingDirectory, isDirectory(directory) else { return nil }
        return try? recordingPath(directory + "/call-\(UUID().uuidString).wav")
    }

    // The call that was dialed or answered with this path.
    func armed(_ call: Call, _ path: String?) {
        guard let id = try? identify(call) else { return }
        recordingPaths[id] = path
    }

    // Call after the Core microphone or gain changes. The SDK then writes each call's
    // flag back, as unmuted without a stream, and a new gain reopens a muted stream.
    func restoreMutes(_ sdk: Core) {
        for call in liveCalls(sdk) where call.conference == nil {
            if let pointer = call.getCobject, let id = ids[pointer], mutedCalls.contains(id) {
                call.microphoneMuted = true
            }
        }
    }

    // Call after the speaker gain changes, which unmutes the current call's stream.
    private func restoreSpeakerMutes(_ sdk: Core) {
        for call in liveCalls(sdk) where call.conference == nil {
            if let pointer = call.getCobject, let id = ids[pointer], mutedSpeakers.contains(id) {
                call.speakerMuted = true
            }
        }
    }

    // In a conference its microphone rules, and a muted speaker would take the leg
    // out of the mix, so merging clears a call's own mutes.
    // Returns what undoes this if the merge fails.
    private func releaseMutes(_ calls: [Call]) throws -> () -> Void {
        let legs = try calls.map { (id: try identify($0), call: $0) }
        let microphones = legs.filter { mutedCalls.contains($0.id) }
        let speakers = legs.filter { mutedSpeakers.contains($0.id) }
        for leg in microphones {
            mutedCalls.remove(leg.id)
            leg.call.microphoneMuted = false
        }
        for leg in speakers {
            mutedSpeakers.remove(leg.id)
            leg.call.speakerMuted = false
        }
        return {
            for leg in microphones where leg.call.conference == nil {
                self.mutedCalls.insert(leg.id)
                leg.call.microphoneMuted = true
            }
            for leg in speakers where leg.call.conference == nil {
                self.mutedSpeakers.insert(leg.id)
                leg.call.speakerMuted = true
            }
        }
    }

    func reportCall(_ call: Call) {
        // Skip calls that are hidden or already released.
        guard let pointer = call.getCobject, let id = ids[pointer],
              !deferredDeclines.contains(pointer) else { return }
        onEvent?(callEvent(id: id, state: String(describing: call.state), call: call))
    }

    // One route change is reported per call and once more for the Core.
    func audioDeviceChanged(_ sdk: Core) {
        guard !deviceEventPending else { return }
        deviceEventPending = true
        let token = eventGeneration
        DispatchQueue.main.async { [weak self, weak sdk] in
            guard let self, let sdk, self.eventGeneration == token else { return }
            self.deviceEventPending = false
            for call in self.liveCalls(sdk) { self.reportCall(call) }
        }
    }

    func audioDevicesUpdated() {
        onEvent?(["kind": "audioDevices", "state": "Changed"])
    }

    func registrationEvent(_ account: Account, _ state: RegistrationState) -> [String: Any] {
        var event: [String: Any] = ["kind": "registration", "state": String(describing: state)]
        event["accountId"] = accounts.find(account)?.id
        event["result"] = sipResult(account.errorInfo)
        return event
    }

    func conferenceState(_ sdk: Core, _ changed: Conference, _ state: Conference.State) {
        guard let conference, conference.value.getCobject == changed.getCobject else { return }
        // The recording result goes out before the conference's ended event.
        conferenceEnding(changed, state)
        reportConference(sdk, state: state)
        if [.Terminated, .Deleted, .CreationFailed].contains(state) {
            self.conference = nil
            reportedConference = nil
        }
    }

    // Call synchronously from the SDK notification, while the mixer still exists.
    func conferenceEnding(_ changed: Conference, _ state: Conference.State) {
        guard let conference, conference.value.getCobject == changed.getCobject,
              [.TerminationPending, .Terminated, .Deleted, .CreationFailed].contains(state) else { return }
        finishConferenceRecording()
        guard conferenceAudio?.id == conference.id else { return }
        conferenceSampler?.invalidate()
        conferenceSampler = nil
        conferenceAudio?.end()
    }

    // Closes the mixer file, which is when the SDK writes the WAV header. Returns
    // nil when nothing records, so every teardown path can call it.
    @discardableResult
    func finishConferenceRecording() -> Bool? {
        guard let path = conferenceRecordingPath, let conference else { return nil }
        conferenceRecordingPath = nil
        // A torn down mixer has closed the file itself, so only the file counts.
        _ = conference.value.stopRecording()
        let saved = !conference.value.isRecording && isWaveFile(path)
        onEvent?(conferenceRecordingEvent(saved ? "Stopped" : "Failed", id: conference.id))
        return saved
    }

    func states(_ sdk: Core?) -> [[String: Any]] {
        var result = accounts.all.map { registrationEvent($0.account, $0.account.state) }
        result += liveCalls(sdk).compactMap { call -> [String: Any]? in
            guard let id = try? identify(call) else { return nil }
            return callEvent(id: id, state: String(describing: call.state), call: call)
        }
        if let snapshot = conferenceSnapshot(sdk) {
            result.append(conferenceEvent(snapshot, state: snapshot.state))
        }
        if conferenceRecordingPath != nil, let conference {
            result.append(conferenceRecordingEvent("Started", id: conference.id))
        }
        return result
    }

    func handle(
        _ method: String, args: [String: Any], sdk: Core?,
        dial: (String, String?, String?, [(name: String, value: String)]) throws -> Call,
        answer: (Call, String?) throws -> Void
    ) throws -> Any? {
        switch method {
        case "getManagedCapabilities":
            var capabilities = [
                "multiCall", "recording", "doNotDisturb", "conference", "audioDevices", "transfer",
                "conferencePresence", "conferenceRecording", "conferenceStatistics", "callDetails",
                "callStatistics", "audioCodecs", "natPolicy", "microphoneGain", "ringtone",
                "conferenceMicrophone", "conferenceAudioSummary", "playback", "userAgent",
                "registrationRefresh", "multipleAccounts", "recordingDirectory", "endedCalls",
                "accountOptions", "incomingCallTimeout", "callMicrophone", "audioLevels",
                "mediaEncryption", "turn", "accountRouting", "callHeaders", "audioProcessing",
                "callSpeaker", "dtmfMode", "tlsPolicy", "callAudioDevices",
            ]
            if SdkFaults.shared.canLog { capabilities.append("logs") }
            #if os(macOS)
            capabilities.append("ringerDevice")
            #endif
            return capabilities
        case "getCalls":
            return try liveCalls(sdk).map { call in
                var snapshot = addressing(call)
                snapshot["id"] = try identify(call)
                snapshot["state"] = String(describing: call.state)
                snapshot["direction"] = call.dir == .Incoming ? "incoming" : "outgoing"
                snapshot["conferenceId"] = conferenceId(for: call)
                snapshot["accountId"] = accountId(for: call)
                snapshot["details"] = details(call, state: call.state)
                let id = try identify(call)
                snapshot["recordFilePath"] = recordingPaths[id]
                snapshot["microphoneMuted"] = mutedCalls.contains(id)
                snapshot["speakerMuted"] = mutedSpeakers.contains(id)
                if let log = call.callLog {
                    snapshot["startedAtMs"] = Int(log.startDate) * 1000
                    // Before the answer the SDK's duration counts the ringing.
                    snapshot["durationMs"] = log.status == .Success ? call.duration * 1000 : 0
                }
                return snapshot
            }
        case "setDoNotDisturb":
            guard let enabled = args["enabled"] as? Bool else { throw invalid("enabled") }
            doNotDisturb = enabled
            if let sdk { applyDnd(sdk) }
        case "dialCall":
            let path = try optionalRecordingPath(args)
            let headers = try managedHeaders(args)
            return try identify(
                dial(string(args, "uri"), path, optionalString(args, "accountId"), headers))
        case "answerCall":
            let id = try string(args, "callId")
            let call = try requireCall(id, sdk)
            guard Self.incomingStates.contains(call.state) else {
                throw ManagedCallFailure("CALL_NOT_RINGING", "There is no ringing call with that id.")
            }
            try answer(call, optionalRecordingPath(args))
        case "rejectCall":
            let call = try requireCall(string(args, "callId"), sdk)
            guard Self.incomingStates.contains(call.state) else {
                throw ManagedCallFailure("CALL_NOT_RINGING", "There is no ringing call with that id.")
            }
            switch args["reason"] {
            case nil, is NSNull, "declined" as String: try call.decline(reason: .Declined)
            case "busy" as String: try call.decline(reason: .Busy)
            default: throw invalid("reason")
            }
        case "hangUpCall":
            try requireCall(string(args, "callId"), sdk).terminate()
        case "holdCall":
            let call = try requireCall(string(args, "callId"), sdk)
            guard call.state == .StreamsRunning, call.conference == nil else {
                throw ManagedCallFailure("CALL_STATE", "Only a running standalone call can be held.")
            }
            try call.pause()
        case "resumeCall":
            let call = try requireCall(string(args, "callId"), sdk)
            guard call.state == .Paused, call.conference == nil else {
                throw ManagedCallFailure("CALL_STATE", "Only a locally held standalone call can resume.")
            }
            try call.resume()
        case "sendDtmf":
            let call = try requireCall(string(args, "callId"), sdk)
            let tone = try string(args, "tone").uppercased()
            guard tone.utf8.count == 1, let byte = tone.utf8.first,
                  "0123456789*#ABCD".utf8.contains(byte) else { throw invalid("tone") }
            guard call.state == .StreamsRunning else {
                throw ManagedCallFailure("CALL_STATE", "DTMF requires running call audio.")
            }
            try call.sendDtmf(dtmf: CChar(bitPattern: byte))
        case "startRecording":
            let id = try string(args, "callId")
            let call = try requireCall(id, sdk)
            guard call.state == .StreamsRunning, call.conference == nil else {
                throw ManagedCallFailure("RECORDING_UNAVAILABLE", "A running standalone call is required.")
            }
            let path = try recordingPath(string(args, "filePath"))
            guard recordingPaths[id] == path else {
                throw ManagedCallFailure("RECORDING_NOT_PREPARED", "Supply this WAV path when dialing or answering.")
            }
            guard !call.isRecording, !recordingCalls.contains(id) else {
                throw ManagedCallFailure("RECORDING_ACTIVE", "This call is already recording.")
            }
            call.startRecording()
            guard call.isRecording else {
                throw ManagedCallFailure("RECORDING_FAILED", "Liblinphone did not start the recorder.")
            }
            recordingCalls.insert(id)
            recordedCalls.insert(id)
            onEvent?(["kind": "recording", "state": "Started", "callId": id])
        case "stopRecording":
            let id = try string(args, "callId")
            let call = try requireCall(id, sdk)
            guard recordingCalls.contains(id), let path = recordingPaths[id] else {
                throw ManagedCallFailure("RECORDING_NOT_ACTIVE", "This call is not recording.")
            }
            call.stopRecording()
            if !call.isRecording { recordingCalls.remove(id) }
            let saved = !call.isRecording && isWaveFile(path)
            onEvent?(["kind": "recording", "state": saved ? "Stopped" : "Failed", "callId": id])
            guard saved else {
                throw ManagedCallFailure("RECORDING_FAILED", "No finalized WAV with audio was produced.")
            }
        case "startConferenceRecording":
            let target = try requireActiveConference(args)
            let id = try string(args, "conferenceId")
            guard conferenceRecordingPath == nil else {
                throw ManagedCallFailure("RECORDING_ACTIVE", "This conference is already recording.")
            }
            let path = try recordingPath(string(args, "filePath"))
            try reserveRecording(path)
            // The SDK reports success even if the file does not open.
            guard target.startRecording(path: path) == 0, target.isRecording else {
                if target.isRecording { _ = target.stopRecording() }
                removeEmptyReservation(path)
                onEvent?(conferenceRecordingEvent("Failed", id: id))
                throw ManagedCallFailure("RECORDING_FAILED", "Liblinphone did not start the recorder.")
            }
            conferenceRecordingPath = path
            onEvent?(conferenceRecordingEvent("Started", id: id))
        case "stopConferenceRecording":
            _ = try requireConference(args)
            guard let saved = finishConferenceRecording() else {
                throw ManagedCallFailure("RECORDING_NOT_ACTIVE", "This conference is not recording.")
            }
            guard saved else {
                throw ManagedCallFailure("RECORDING_FAILED", "No finalized WAV with audio was produced.")
            }
        case "createConference":
            guard let sdk, let callIds = args["callIds"] as? [String],
                  callIds.count >= 2, Set(callIds).count == callIds.count else {
                throw invalid("callIds")
            }
            guard conference == nil else {
                throw ManagedCallFailure("CONFERENCE_ACTIVE", "Only one local conference is managed.")
            }
            let calls = try callIds.map { try mergeableCall($0, sdk) }
            for (index, call) in calls.enumerated() {
                try requireDistinctRemote(call, from: calls[..<index])
            }
            try requireCurrentCallNotRecording(sdk)
            // SDK 5.5.49 crashes when it creates a conference without an account.
            guard sdk.defaultAccount != nil else {
                throw ManagedCallFailure("NOT_REGISTERED", "Register the SIP account before creating a conference.")
            }
            let params = try sdk.createConferenceParams(conference: nil)
            params.audioEnabled = true
            params.videoEnabled = false
            params.chatEnabled = false
            params.localParticipantEnabled = true
            // Keep the mixer when one leg remains instead of ending the conference.
            params.oneParticipantConferenceEnabled = true
            params.conferenceFactoryAddress = nil
            let value = try sdk.createConferenceWithParams(params: params)
            let id = UUID().uuidString
            conference = (id, value)
            let audio = ConferenceAudio(id: id)
            let remute = try releaseMutes(calls)
            guard merge(calls, into: value) else {
                remute()
                // Keep the ID of a mixer that still has calls visible to the app.
                if let snapshot = conferenceSnapshot(sdk), !snapshot.callIds.isEmpty {
                    trackConferenceAudio(audio, sdk)
                    reportedConference = snapshot
                    onEvent?(conferenceEvent(snapshot, state: "RollbackFailed"))
                }
                throw ManagedCallFailure("CONFERENCE_FAILED", "Liblinphone could not merge all selected calls.")
            }
            trackConferenceAudio(audio, sdk)
            syncConference(sdk)
            return id
        case "addConferenceCall":
            let target = try requireActiveConference(args)
            let call = try mergeableCall(string(args, "callId"), sdk)
            try requireDistinctRemote(call, from: conferenceCalls(sdk)[...])
            try requireCurrentCallNotRecording(sdk)
            let remute = try releaseMutes([call])
            do {
                try withMixerEchoCanceller(target) { try target.addParticipant(call: call) }
            } catch {
                remute()
                throw error
            }
            // The SDK joins the local user for a running leg but not for a held
            // one. The snapshot shows it when another call blocks the audio.
            _ = join(target)
            syncConference(sdk)
        case "removeConferenceCall":
            let target = try requireConference(args)
            let call = try requireCall(string(args, "callId"), sdk)
            guard call.conference?.getCobject == target.getCobject else {
                throw ManagedCallFailure("CALL_NOT_IN_CONFERENCE", "This call is not in that conference.")
            }
            guard remove(call, from: target) else {
                throw ManagedCallFailure("CONFERENCE_FAILED", "Liblinphone could not remove the call.")
            }
            syncConference(sdk)
        case "leaveConference":
            let target = try requireActiveConference(args)
            if target.isIn { _ = target.leave() }
            guard !target.isIn else {
                throw ManagedCallFailure("CONFERENCE_FAILED", "Liblinphone could not leave the conference.")
            }
            syncConference(sdk)
        case "rejoinConference":
            let target = try requireActiveConference(args)
            if !target.isIn { try requireCurrentCallNotRecording(sdk) }
            guard join(target) else {
                throw ManagedCallFailure(
                    "CONFERENCE_FAILED", "Liblinphone could not rejoin while another call uses the audio.")
            }
            syncConference(sdk)
        case "getConference":
            return conferenceSnapshot(sdk)?.wire
        case "setConferenceMicrophoneMuted":
            let target = try requireActiveConference(args)
            guard let muted = args["muted"] as? Bool else { throw invalid("muted") }
            target.microphoneMuted = muted
            guard target.microphoneMuted == muted else {
                throw ManagedCallFailure("CONFERENCE_FAILED", "Liblinphone could not change the microphone.")
            }
            syncConference(sdk)
        case "getConferenceStatistics":
            let target = try requireConference(args)
            return try conferenceStatistics(target, id: string(args, "conferenceId"), sdk: requireCore(sdk))
        case "getConferenceAudioSummary":
            return conferenceAudio?.wire
        case "getCallStatistics":
            return try legStatistics(requireCall(string(args, "callId"), sdk))
        case "endConference":
            let target = try requireConference(args)
            finishConferenceRecording()
            guard target.terminate() == 0 else {
                throw ManagedCallFailure("CONFERENCE_FAILED", "Liblinphone could not end the conference.")
            }
        case "transferCall":
            let call = try transferableCall(string(args, "callId"), sdk)
            let uri = try string(args, "uri")
            let lower = uri.lowercased()
            guard lower.hasPrefix("sip:") || lower.hasPrefix("sips:"),
                  let target = try? Factory.Instance.createAddress(addr: uri),
                  target.isSip, target.domain?.isEmpty == false else { throw invalid("uri") }
            try call.transferTo(referTo: target)
        case "transferCallToCall":
            let source = try string(args, "callId")
            let target = try string(args, "targetCallId")
            guard source != target else { throw invalid("targetCallId") }
            let call = try transferableCall(source, sdk)
            try call.transferToAnother(dest: transferableCall(target, sdk))
        case "getAudioDevices":
            return (sdk?.extendedAudioDevices ?? []).map { device in
                ["id": device.id, "name": device.deviceName,
                 "canRecord": device.hasCapability(capability: .CapabilityRecord),
                 "canPlay": device.hasCapability(capability: .CapabilityPlay),
                 "type": String(describing: device.type)] as [String: Any]
            }
        case "setAudioDevices":
            let sdk = try requireCore(sdk)
            let input = try resolveDevice(args, key: "inputId", core: sdk, capability: .CapabilityRecord)
            let output = try resolveDevice(args, key: "outputId", core: sdk, capability: .CapabilityPlay)
            if let callId = try optionalString(args, "callId") {
                let call = try requireCall(callId, sdk)
                guard call.conference == nil else {
                    throw ManagedCallFailure("CALL_STATE", "Use the conference's devices for this call.")
                }
                if let input { call.inputAudioDevice = input }
                if let output { call.outputAudioDevice = output }
                return nil
            }
            if let input {
                sdk.defaultInputAudioDevice = input
                sdk.inputAudioDevice = input
            }
            if let output {
                sdk.defaultOutputAudioDevice = output
                sdk.outputAudioDevice = output
            }
        case "setRingerDevice":
            #if os(macOS)
            try setRinger(string(args, "deviceId"), requireCore(sdk))
            #else
            throw ManagedCallFailure("UNSUPPORTED", "The system selects the ringer device.")
            #endif
        case "getAudioCodecs":
            return try selectableCodecs(requireCore(sdk)).map { codec in
                ["id": codecId(codec), "name": codec.mimeType, "clockRateHz": codec.clockRate,
                 "channels": codec.channels, "enabled": codec.enabled()] as [String: Any]
            }
        case "setAudioCodecs":
            try setCodecs(args["codecIds"] as? [String] ?? [], requireCore(sdk))
        case "setNatPolicy":
            try setNatPolicy(args, requireCore(sdk))
        case "setMicrophoneGain":
            let sdk = try requireCore(sdk)
            guard let decibels = args["decibels"] as? Double, Float(decibels).isFinite else {
                throw invalid("decibels")
            }
            sdk.micGainDb = Float(decibels)
            // A new gain unmutes the current call's stream, so mute it again.
            if !sdk.micEnabled { sdk.micEnabled = false }
            restoreMutes(sdk)
        case "setRingtone":
            try setRingtone(args, requireCore(sdk))
        case "setUserAgent":
            let sdk = try requireCore(sdk)
            try sdk.setUserAgent(name: token(args, "name"), version: token(args, "version"))
        case "startPlayback":
            try startPlayback(args, requireCore(sdk))
        case "stopPlayback":
            stopPlayback()
        case "isPlaybackActive":
            return player?.state == .Playing
        case "refreshRegistration":
            try accounts.refresh(optionalString(args, "accountId"))
        case "getAccounts":
            return accounts.all.map { entry -> [String: Any] in
                var value: [String: Any] = [
                    "id": entry.id,
                    "identity": entry.account.params?.identityAddress?.asStringUriOnly() ?? "",
                    "state": String(describing: entry.account.state),
                ]
                value["result"] = sipResult(entry.account.errorInfo)
                return value
            }
        case "setRecordingDirectory":
            recordingDirectory = try directory(args)
        case "takeEndedCalls":
            defer { endedCalls.removeAll() }
            return endedCalls
        case "setIncomingCallTimeout":
            guard let seconds = args["seconds"] as? Int, seconds >= 1, seconds <= Int(Int32.max) else {
                throw invalid("seconds")
            }
            try requireCore(sdk).incTimeout = seconds
        case "setCallMicrophoneMuted":
            let id = try string(args, "callId")
            guard let muted = args["muted"] as? Bool else { throw invalid("muted") }
            let call = try requireCall(id, sdk)
            guard call.conference == nil else {
                throw ManagedCallFailure("CALL_STATE", "Use the conference microphone for this call.")
            }
            if muted { mutedCalls.insert(id) } else { mutedCalls.remove(id) }
            call.microphoneMuted = muted
        case "setCallSpeakerMuted":
            let id = try string(args, "callId")
            guard let muted = args["muted"] as? Bool else { throw invalid("muted") }
            let call = try requireCall(id, sdk)
            guard call.conference == nil else {
                throw ManagedCallFailure("CALL_STATE", "The conference plays this call.")
            }
            if muted { mutedSpeakers.insert(id) } else { mutedSpeakers.remove(id) }
            call.speakerMuted = muted
        case "setLogLevel":
            try SdkFaults.shared.logs(optionalString(args, "level"), for: self) { [weak self] entry in
                self?.onEvent?(entry)
            }
        case "setMediaEncryption":
            try setMediaEncryption(args, requireCore(sdk))
        case "getCallHeader":
            let call = try requireCall(string(args, "callId"), sdk)
            let name = try string(args, "name")
            guard isHeaderName(name) else { throw invalid("name") }
            let value = call.remoteParams?.getCustomHeader(headerName: name)
            return value?.isEmpty == false ? value : nil
        case "setAudioProcessing":
            try setAudioProcessing(args, requireCore(sdk))
        case "setSpeakerGain":
            let sdk = try requireCore(sdk)
            guard let decibels = args["decibels"] as? Double, Float(decibels).isFinite else {
                throw invalid("decibels")
            }
            let changed = sdk.playbackGainDb != Float(decibels)
            sdk.playbackGainDb = Float(decibels)
            restoreSpeakerMutes(sdk)
            // The mixer's local stream reads the gain only when it is created, so
            // join again. While another call locks the audio the SDK would not let
            // the local user back in; the gain then applies at the next join.
            if changed, let target = conference?.value, target.isIn, !sdk.soundResourcesLocked() {
                _ = target.leave()
                _ = join(target)
                syncConference(sdk)
            }
        case "setDtmfMode":
            let sdk = try requireCore(sdk)
            let mode = try string(args, "mode")
            guard ["rfc4733", "sipInfo"].contains(mode) else { throw invalid("mode") }
            sdk.useRfc2833ForDtmf = mode == "rfc4733"
            sdk.useInfoForDtmf = mode == "sipInfo"
        case "setTlsPolicy":
            try setTlsPolicy(args, requireCore(sdk))
        default:
            throw ManagedCallFailure("UNSUPPORTED", "Unsupported managed SDK operation.")
        }
        return nil
    }

    // Whether a call of this account exists. Ended calls do not count.
    func hasLiveCall(_ entry: ManagedAccount, _ sdk: Core?) -> Bool {
        liveCalls(sdk).contains { accountId(for: $0) == entry.id }
    }

    // The account the SDK assigned to the call, if it is one of ours.
    func accountId(for call: Call) -> String? {
        accounts.find(call.params?.account)?.id
    }

    private func requireCore(_ sdk: Core?) throws -> Core {
        guard let sdk else { throw ManagedCallFailure("NOT_READY", "Start the managed Core first.") }
        return sdk
    }

    private func liveCalls(_ sdk: Core?) -> [Call] {
        (sdk?.calls ?? []).filter { call in
            guard !Self.endingStates.contains(call.state) else { return false }
            if let pointer = call.getCobject, deferredDeclines.contains(pointer) {
                return false
            }
            return true
        }
    }

    private func addressing(_ call: Call) -> [String: Any] {
        guard let address = call.remoteAddress else { return [:] }
        var values: [String: Any] = ["remoteUri": address.asStringUriOnly()]
        if let name = address.displayName, !name.isEmpty {
            values["remoteDisplayName"] = name
        }
        return values
    }

    private func callEvent(id: String, state: String, call: Call) -> [String: Any] {
        var event = addressing(call)
        event["kind"] = "call"
        event["callId"] = id
        event["state"] = state
        event["direction"] = call.dir == .Incoming ? "incoming" : "outgoing"
        event["conferenceId"] = conferenceId(for: call)
        event["accountId"] = accountId(for: call)
        event["details"] = details(call, state: call.state)
        return event
    }

    // Absent keys mean that the SDK does not know the value.
    private func details(_ call: Call, state: Call.State) -> [String: Any] {
        var values: [String: Any] = [:]
        values["remoteHeld"] = remoteHeld(call, state: state)
        let transfer = call.transferState
        if transfer != .Idle { values["transferState"] = String(describing: transfer) }
        if Self.endingStates.contains(state) {
            values["outcome"] = call.callLog.map { String(describing: $0.status) }
        }
        values["result"] = sipResult(call.errorInfo)
        values["inputDeviceId"] = call.inputAudioDevice?.id
        values["outputDeviceId"] = call.outputAudioDevice?.id
        return values
    }

    private func remoteHeld(_ call: Call, state: Call.State) -> Bool? {
        guard state != .PausedByRemote else { return true }
        guard Self.negotiatedStates.contains(state), let remote = call.remoteParams else { return nil }
        switch remote.audioDirection {
        case .SendOnly: return true
        // A remote end may also answer a local hold with inactive.
        case .Inactive: return Self.localHoldStates.contains(state) ? nil : true
        default: return false
        }
    }

    // Codes, names and the reason phrase, which is text from the server. Warnings
    // are left out.
    private func sipResult(_ info: ErrorInfo?) -> [String: Any]? {
        guard let info else { return nil }
        var result: [String: Any] = [:]
        // A BYE can carry a Q.850 cause instead of a SIP status.
        let isSip = info.proto.map { $0.isEmpty || $0.uppercased() == "SIP" } ?? true
        if isSip, info.protocolCode > 0 { result["sipCode"] = info.protocolCode }
        if info.reason != .None { result["reason"] = String(describing: info.reason) }
        if info.retryAfter > 0 { result["retryAfterSeconds"] = info.retryAfter }
        if let phrase = info.phrase, !phrase.isEmpty { result["message"] = phrase }
        return result.isEmpty ? nil : result
    }

    private func conferenceId(for call: Call) -> String? {
        guard let conference, let pointer = call.conference?.getCobject,
              pointer == conference.value.getCobject else { return nil }
        return conference.id
    }

    private func identify(_ call: Call) throws -> String {
        guard let pointer = call.getCobject else {
            throw ManagedCallFailure("NO_CALL", "The native call has been released.")
        }
        if let id = ids[pointer] { return id }
        let id = UUID().uuidString
        ids[pointer] = id
        return id
    }

    private func requireCall(_ id: String, _ sdk: Core?) throws -> Call {
        guard let call = liveCalls(sdk).first(where: { call in
            guard let pointer = call.getCobject else { return false }
            return ids[pointer] == id
        }) else {
            throw ManagedCallFailure("NO_CALL", "Unknown or released call id.")
        }
        return call
    }

    private func mergeableCall(_ id: String, _ sdk: Core?) throws -> Call {
        let call = try requireCall(id, sdk)
        guard Self.mergeableStates.contains(call.state), call.conference == nil, !call.isRecording else {
            throw ManagedCallFailure("CALL_NOT_MERGEABLE", "Use established standalone calls; stop recording first.")
        }
        return call
    }

    private func transferableCall(_ id: String, _ sdk: Core?) throws -> Call {
        let call = try requireCall(id, sdk)
        guard Self.mergeableStates.contains(call.state), call.conference == nil,
              !call.isRecording else {
            throw ManagedCallFailure("CALL_NOT_TRANSFERABLE", "Use an established standalone call; stop recording first.")
        }
        return call
    }

    private func applyDnd(_ sdk: Core) {
        sdk.disableCallRinging(yesno: doNotDisturb)
        sdk.autoSendRingingEnabled = !doNotDisturb
    }

    private func requireConference(_ args: [String: Any]) throws -> Conference {
        let id = try string(args, "conferenceId")
        guard let conference, conference.id == id else {
            throw ManagedCallFailure("NO_CONFERENCE", "Unknown or ended conference id.")
        }
        return conference.value
    }

    private func requireActiveConference(_ args: [String: Any]) throws -> Conference {
        let target = try requireConference(args)
        guard target.state == .Created else {
            throw ManagedCallFailure("CONFERENCE_STATE", "This local conference is not active.")
        }
        return target
    }

    private func conferenceCalls(_ sdk: Core?) -> [Call] {
        liveCalls(sdk).filter { conferenceId(for: $0) != nil }
    }

    private func conferenceStatistics(_ target: Conference, id: String, sdk: Core) -> [String: Any] {
        var result: [String: Any] = [
            "conferenceId": id,
            "joined": target.isIn,
            "echoCancellationEnabled": sdk.echoCancellationEnabled,
            "legs": conferenceCalls(sdk).compactMap(legStatistics),
        ]
        result["echoCancellerFilter"] = mixerEchoCanceller(sdk)
        // Only the device type: names and ids can identify people.
        result["inputRoute"] = target.inputAudioDevice.map { String(describing: $0.type) }
        result["outputRoute"] = target.outputAudioDevice.map { String(describing: $0.type) }
        return result
    }

    // Absent keys mean unavailable. The SDK returns 0 for values it does not know yet.
    private func legStatistics(_ call: Call) -> [String: Any]? {
        guard let id = try? identify(call) else { return nil }
        var leg: [String: Any] = ["callId": id]
        if let payload = call.currentParams?.usedAudioPayloadType {
            leg["codec"] = payload.mimeType.isEmpty ? nil : payload.mimeType
            leg["clockRateHz"] = payload.clockRate > 0 ? payload.clockRate : nil
        }
        if call.state == .StreamsRunning {
            leg["receivedLevelDb"] = level(call.playVolume)
            // In the local mixer the SDK unlinks a leg's own send meter.
            if call.conference == nil { leg["sentLevelDb"] = level(call.recordVolume) }
        }
        let quality = call.currentQuality
        if quality >= 0 { leg["quality"] = finite(quality) }
        if Self.mergeableStates.contains(call.state), let encryption = call.currentParams?.mediaEncryption {
            switch encryption {
            case .None: leg["mediaEncryption"] = "none"
            case .SRTP: leg["mediaEncryption"] = "srtp"
            case .DTLS: leg["mediaEncryption"] = "dtlsSrtp"
            case .ZRTP: leg["mediaEncryption"] = "zrtp"
            }
        }
        guard let stats = call.audioStats else { return leg }
        let sent = stats.rtpPacketSent
        let received = stats.rtpPacketRecv
        leg["packetsSent"] = Int(clamping: sent)
        leg["packetsReceived"] = Int(clamping: received)
        if received > 0 {
            leg["packetsLost"] = Int(clamping: stats.rtpCumPacketLoss)
            leg["packetsLate"] = Int(clamping: stats.latePacketsCumulativeNumber)
            leg["lossPercent"] = finite(stats.localLossRate)
            leg["latePercent"] = finite(stats.localLateRate)
            leg["receiveKbps"] = finite(stats.downloadBandwidth)
        }
        if sent > 0 { leg["sendKbps"] = finite(stats.uploadBandwidth) }
        if let delay = finite(stats.roundTripDelay), delay > 0 {
            leg["roundTripMs"] = delay * 1000
            // Without a usable RTCP report the getter only logs a warning.
            leg["remoteLossPercent"] = finite(stats.receiverLossRate)
        }
        if let jitter = finite(stats.jitterBufferSizeMs), jitter > 0 { leg["jitterBufferMs"] = jitter }
        return leg
    }

    // -120 dBm0 is the SDK's value for no audio or no level.
    private func level(_ value: Float) -> Double? {
        value > -120 ? finite(value) : nil
    }

    private func finite(_ value: Float) -> Double? {
        value.isFinite ? Double(value) : nil
    }

    private func conferenceSnapshot(_ sdk: Core?, state: Conference.State? = nil) -> ConferenceSnapshot? {
        guard let conference else { return nil }
        let callIds = conferenceCalls(sdk).compactMap { try? identify($0) }
        let joined = conference.value.isIn
        let muted = conference.value.microphoneMuted
        return ConferenceSnapshot(
            id: conference.id,
            state: String(describing: state ?? conference.value.state),
            joined: joined,
            callIds: callIds,
            microphoneMuted: muted,
            speakingCallIds: callIds.filter(speakers.contains),
            // The legacy mute call switches the Core's microphone, not the mixer's.
            localSpeaking: joined && !muted && conference.value.core?.micEnabled == true
                && speakers.contains(Self.localSpeaker))
    }

    private static let localSpeaker = ""

    // Marks the TURN credential among the SDK's own. No SIP server challenges
    // with this realm.
    private static let turnRealm = "linphone_sdk_flutter turn"

    private func sampleSpeakers(_ sdk: Core) {
        var levels: [String: Float] = [:]
        if let conference, conference.value.state == .Created {
            levels[Self.localSpeaker] = conference.value.inputVolume
            for call in conferenceCalls(sdk) where call.state == .StreamsRunning {
                if let id = try? identify(call) { levels[id] = call.playVolume }
            }
        }
        speakers.sample(levels)
        syncConference(sdk)
    }

    // Only a conference that came up replaces the last summary.
    private func trackConferenceAudio(_ audio: ConferenceAudio, _ sdk: Core) {
        conferenceAudio = audio
        conferenceAudio?.callIds = Set(conferenceCalls(sdk).compactMap { try? identify($0) })
        conferenceSampler?.invalidate()
        speakers = Speakers()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self, weak sdk] _ in
            guard let self, let sdk else { return }
            self.sampleSpeakers(sdk)
            // The summary samples once a second.
            if self.speakers.everySecond {
                self.conferenceAudio?.sample(self.conferenceCalls(sdk).compactMap(self.legStatistics))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        conferenceSampler = timer
    }

    private func conferenceEvent(_ snapshot: ConferenceSnapshot, state: String) -> [String: Any] {
        ["kind": "conference", "state": state, "conferenceId": snapshot.id, "conference": snapshot.wire]
    }

    private func conferenceRecordingEvent(_ state: String, id: String) -> [String: Any] {
        ["kind": "recording", "state": state, "conferenceId": id]
    }

    private func reportConference(_ sdk: Core?, state: Conference.State? = nil) {
        guard let snapshot = conferenceSnapshot(sdk, state: state) else { return }
        reportedConference = snapshot
        if conferenceAudio?.id == snapshot.id { conferenceAudio?.callIds.formUnion(snapshot.callIds) }
        onEvent?(conferenceEvent(snapshot, state: snapshot.state))
    }

    // Reports membership, joined and microphone changes, which have no SDK state callback.
    private func syncConference(_ sdk: Core?) {
        guard let snapshot = conferenceSnapshot(sdk), snapshot != reportedConference else { return }
        reportConference(sdk)
    }

    // Without a built-in echo canceller the SDK uses WebRTC by default. That needs
    // at least 16 kHz, so 8 kHz calls (PCMU, PCMA) would get none. A stream picks
    // its canceller when it is created, so Speex stays selected and WebRTC is
    // selected only while the SDK creates the 16 kHz mixer's local stream.
    private static let standaloneEchoCanceller = "MSSpeexEC"
    private static let mixerEchoCanceller = "MSWebRTCAEC"

    private func mixerEchoCanceller(_ sdk: Core) -> String {
        sdk.isMediaFilterSupported(filtername: Self.mixerEchoCanceller)
            ? Self.mixerEchoCanceller : Self.standaloneEchoCanceller
    }

    // Wrap each SDK call that can join the local user.
    private func withMixerEchoCanceller<T>(_ target: Conference, _ join: () throws -> T) rethrows -> T {
        guard let sdk = target.core else { return try join() }
        sdk.echoCancellerFilterName = mixerEchoCanceller(sdk)
        defer { sdk.echoCancellerFilterName = Self.standaloneEchoCanceller }
        return try join()
    }

    private func join(_ target: Conference) -> Bool {
        if !target.isIn { withMixerEchoCanceller(target) { _ = target.enter() } }
        return target.isIn
    }

    // The 5.5.49 result is not a status (0 and 1 both follow successful
    // removals) and the Swift wrapper throws on 1, so check the membership.
    private func remove(_ call: Call, from target: Conference) -> Bool {
        try? target.removeParticipant(call: call)
        return call.conference?.getCobject != target.getCobject
    }

    // Joins every leg and the local user, or takes the admitted legs out again.
    // Do not use addParticipants(calls:): it returns 1 on success in 5.5.49,
    // which the Swift wrapper throws as an error.
    private func merge(_ calls: [Call], into target: Conference) -> Bool {
        var joined: [Call] = []
        for call in calls {
            guard (try? withMixerEchoCanceller(target) { try target.addParticipant(call: call) }) != nil else { break }
            joined.append(call)
        }
        if joined.count == calls.count, join(target) { return true }
        for call in joined { _ = remove(call, from: target) }
        // Terminating a mixer that still has legs would hang them up.
        if target.participantCount == 0, [.CreationPending, .Created].contains(target.state) {
            _ = target.terminate()
        }
        return false
    }

    // The SDK hangs up an existing leg when another call to the same peer joins.
    private func requireDistinctRemote(_ call: Call, from others: ArraySlice<Call>) throws {
        guard let remote = call.remoteAddress else { return }
        if others.contains(where: { $0.remoteAddress?.weakEqual(address2: remote) == true }) {
            throw ManagedCallFailure("CALL_NOT_MERGEABLE", "Conference calls need different remote SIP addresses.")
        }
    }

    // Joining the mixer makes the SDK hold the current standalone call.
    private func requireCurrentCallNotRecording(_ sdk: Core?) throws {
        guard sdk?.currentCall?.isRecording != true else {
            throw ManagedCallFailure("RECORDING_ACTIVE", "Stop recording the current call first.")
        }
    }

    private func resolveDevice(
        _ args: [String: Any], key: String, core: Core, capability: AudioDevice.Capabilities
    ) throws -> AudioDevice? {
        if args[key] == nil || args[key] is NSNull { return nil }
        let id = try string(args, key)
        guard let device = core.extendedAudioDevices.first(where: {
            $0.id == id && $0.hasCapability(capability: capability)
        }) else {
            throw ManagedCallFailure("AUDIO_DEVICE_NOT_FOUND", "The requested audio device is unavailable.")
        }
        return device
    }

    #if os(macOS)
    // setAudioDevices does not touch this choice.
    private func setRinger(_ id: String, _ sdk: Core) throws {
        let devices = sdk.extendedAudioDevices
        guard devices.contains(where: { $0.id == id && $0.hasCapability(capability: .CapabilityPlay) }) else {
            throw ManagedCallFailure("AUDIO_DEVICE_UNAVAILABLE", "The requested ringer device is unavailable.")
        }
        for device in devices {
            device.useForRinging = device.id == id && device.hasCapability(capability: .CapabilityPlay)
        }
    }
    #endif

    private func codecId(_ codec: PayloadType) -> String {
        "\(codec.mimeType)/\(codec.clockRate)/\(codec.channels)"
    }

    // DTMF events and comfort noise are not codecs that a user can choose.
    private func selectableCodecs(_ sdk: Core) -> [PayloadType] {
        sdk.audioPayloadTypes.filter { !["telephone-event", "cn"].contains($0.mimeType.lowercased()) }
    }

    private func setCodecs(_ ids: [String], _ sdk: Core) throws {
        let codecs = selectableCodecs(sdk)
        let selected = ids.map { id in codecs.filter { codecId($0) == id } }
        guard !ids.isEmpty, Set(ids).count == ids.count, !selected.contains(where: { $0.isEmpty }) else {
            throw invalid("codecIds")
        }
        for codec in codecs { _ = codec.enable(enabled: ids.contains(codecId(codec))) }
        // The SDK appends the codecs that are not in this list.
        sdk.audioPayloadTypes = selected.flatMap { $0 }
    }

    private func setNatPolicy(_ args: [String: Any], _ sdk: Core) throws {
        guard let ice = args["iceEnabled"] as? Bool else { throw invalid("iceEnabled") }
        let hasServer = args["stunServer"] != nil && !(args["stunServer"] is NSNull)
        var server = hasServer ? try token(args, "stunServer") : nil
        var turn: (username: String, password: String, transport: String)?
        if args["turnHost"] != nil, !(args["turnHost"] is NSNull) {
            // The SDK has one server for STUN and TURN.
            guard ice, !hasServer else { throw invalid("turnHost") }
            let host = try token(args, "turnHost")
            guard host.range(of: "^[A-Za-z0-9.\\-]+$", options: .regularExpression) != nil else {
                throw invalid("turnHost")
            }
            guard let port = args["turnPort"] as? Int, port >= 1, port <= 65535 else { throw invalid("turnPort") }
            server = "\(host):\(port)"
            let transport = try string(args, "turnTransport")
            guard ["udp", "tcp", "tls"].contains(transport) else { throw invalid("turnTransport") }
            turn = (try line(args, "turnUsername"), try line(args, "turnPassword"), transport)
        }
        let credential = try turn.map {
            try Factory.Instance.createAuthInfo(
                username: $0.username, userid: nil, passwd: $0.password, ha1: nil,
                realm: Self.turnRealm, domain: nil)
        }
        let policy = try sdk.createNatPolicy()
        policy.clear()
        policy.stunServer = server
        policy.stunEnabled = server != nil && turn == nil
        policy.iceEnabled = ice
        policy.turnEnabled = turn != nil
        policy.udpTurnTransportEnabled = turn?.transport == "udp"
        policy.tcpTurnTransportEnabled = turn?.transport == "tcp"
        policy.tlsTurnTransportEnabled = turn?.transport == "tls"
        policy.stunServerUsername = turn?.username
        policy.upnpEnabled = false
        for auth in sdk.authInfoList where auth.realm == Self.turnRealm { sdk.removeAuthInfo(info: auth) }
        if let credential, let username = turn?.username {
            sdk.addAuthInfo(info: credential)
            // The SDK looks TURN up by the username alone and takes the first
            // entry with a realm other than the TURN server's: ours, or an
            // account's once its server has asked for it. So the others go behind
            // ours.
            for auth in sdk.authInfoList where auth.username == username && auth.realm != Self.turnRealm {
                sdk.removeAuthInfo(info: auth)
                sdk.addAuthInfo(info: auth)
            }
        }
        sdk.natPolicy = policy
    }

    private func setMediaEncryption(_ args: [String: Any], _ sdk: Core) throws {
        let encryption: MediaEncryption
        switch try string(args, "encryption") {
        case "none": encryption = .None
        case "srtp": encryption = .SRTP
        case "dtlsSrtp": encryption = .DTLS
        default: throw invalid("encryption")
        }
        guard let mandatory = args["mandatory"] as? Bool, !mandatory || encryption != .None else {
            throw invalid("mandatory")
        }
        guard encryption == .None || sdk.mediaEncryptionSupported(menc: encryption) else {
            throw ManagedCallFailure("UNSUPPORTED", "The SDK was built without this encryption.")
        }
        try sdk.setMediaencryption(newValue: encryption)
        sdk.mediaEncryptionMandatory = mandatory
    }

    private func setAudioProcessing(_ args: [String: Any], _ sdk: Core) throws {
        func flag(_ key: String) throws -> Bool? {
            if args[key] == nil || args[key] is NSNull { return nil }
            guard let value = args[key] as? Bool else { throw invalid(key) }
            return value
        }
        let echo = try flag("echoCancellation")
        let noise = try flag("noiseSuppression")
        let gain = try flag("automaticGain")
        guard echo != nil || noise != nil || gain != nil else { throw invalid("echoCancellation") }
        let has = { (name: String) in sdk.isMediaFilterSupported(filtername: name) }
        // All are checked before anything changes.
        guard echo != true || has(Self.standaloneEchoCanceller) || has(Self.mixerEchoCanceller),
              noise != true || has("MSNoiseSuppressor"), gain != true || has("MSVolume") else {
            throw ManagedCallFailure("UNSUPPORTED", "The SDK lacks this audio filter.")
        }
        if let echo { sdk.echoCancellationEnabled = echo }
        if let noise { sdk.noiseSuppressionEnabled = noise }
        if let gain { sdk.agcEnabled = gain }
    }

    private func setTlsPolicy(_ args: [String: Any], _ sdk: Core) throws {
        guard let verify = args["verifyServer"] as? Bool else { throw invalid("verifyServer") }
        var path: String?
        if args["rootCertificatesPath"] != nil, !(args["rootCertificatesPath"] is NSNull) {
            let file = try line(args, "rootCertificatesPath")
            var directory: ObjCBool = false
            guard file.hasPrefix("/"), FileManager.default.fileExists(atPath: file, isDirectory: &directory),
                  !directory.boolValue, FileManager.default.isReadableFile(atPath: file) else {
                throw invalid("rootCertificatesPath")
            }
            path = file
        }
        if defaultRootCa == nil { defaultRootCa = .some(sdk.rootCa) }
        sdk.rootCa = path ?? defaultRootCa ?? nil
        sdk.verifyServerCertificates(yesno: verify)
        sdk.verifyServerCn(yesno: verify)
    }

    private func setRingtone(_ args: [String: Any], _ sdk: Core) throws {
        var ringtone = sdkRingtone
        let custom = args["filePath"] != nil && !(args["filePath"] is NSNull)
        if custom {
            guard let path = existingWaveFile(args) else {
                throw ManagedCallFailure("INVALID_RINGTONE", "Choose an existing, readable WAV file.")
            }
            #if os(iOS)
            // The iOS ringtone player parses this as a URL, so escape the path.
            ringtone = URL(fileURLWithPath: path).absoluteString
            #else
            ringtone = path
            #endif
        }
        guard custom || customRingtone else { return }
        if !customRingtone { sdkRingtone = sdk.ring }
        customRingtone = custom
        sdk.ring = ringtone
    }

    private func startPlayback(_ args: [String: Any], _ sdk: Core) throws {
        guard liveCalls(sdk).isEmpty else {
            throw ManagedCallFailure("CALL_ACTIVE", "End the current call before playing a file.")
        }
        let start = try milliseconds(args, "startMs") ?? 0
        let end = try milliseconds(args, "endMs")
        guard start < end ?? Int.max else { throw invalid("endMs") }
        let unplayable = ManagedCallFailure("PLAYBACK_FILE_ERROR", "Choose an existing, readable PCM WAV file.")
        guard let path = existingWaveFile(args) else { throw unplayable }
        guard let device = sdk.outputAudioDevice ?? sdk.defaultOutputAudioDevice,
              let next = try? sdk.createLocalPlayer(
                  soundCardName: device.id, videoDisplayName: nil, windowId: nil) else {
            throw ManagedCallFailure("AUDIO_DEVICE_UNAVAILABLE", "No output device is available.")
        }
        guard (try? next.open(filename: path)) != nil else { throw unplayable }
        let duration = next.duration
        guard start < duration else {
            next.close()
            throw invalid("startMs")
        }
        stopPlayback()
        guard start == 0 || (try? next.seek(timeMs: start)) != nil, (try? next.start()) != nil else {
            next.close()
            throw unplayable
        }
        player = next
        next.addDelegate(delegate: PlayerDelegateStub(onEofReached: { [weak self] ended in
            // The player must not be released inside its own callback.
            DispatchQueue.main.async {
                if self?.player === ended { self?.stopPlayback() }
            }
        }))
        if let end, end < duration { stopPlayback(next, at: end) }
    }

    private func stopPlayback(_ player: Player, at end: Int) {
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self, weak player] _ in
            guard let self, let player, self.player === player,
                  player.currentPosition >= end else { return }
            self.stopPlayback()
        }
        RunLoop.main.add(timer, forMode: .common)
        playbackEndTimer = timer
    }

    private func stopPlayback() {
        playbackEndTimer?.invalidate()
        playbackEndTimer = nil
        player?.close()
        player = nil
    }

    private func milliseconds(_ args: [String: Any], _ key: String) throws -> Int? {
        if args[key] == nil || args[key] is NSNull { return nil }
        guard let value = args[key] as? Int, value >= 0, value <= Int(Int32.max) else { throw invalid(key) }
        return value
    }

    private func existingWaveFile(_ args: [String: Any]) -> String? {
        guard let raw = args["filePath"] as? String, raw.hasPrefix("/"), !raw.utf8.contains(0) else { return nil }
        let file = URL(fileURLWithPath: raw)
        let path = file.resolvingSymlinksInPath().path
        guard file.pathExtension.lowercased() == "wav", isWaveFile(path) else { return nil }
        return path
    }

    private func optionalRecordingPath(_ args: [String: Any]) throws -> String? {
        if args["recordFilePath"] == nil || args["recordFilePath"] is NSNull { return nil }
        return try recordingPath(string(args, "recordFilePath"))
    }

    // The SDK's writer looks for the first ".wav" in the whole path.
    private func directory(_ args: [String: Any]) throws -> String? {
        guard let raw = try optionalString(args, "directoryPath") else { return nil }
        let path = URL(fileURLWithPath: raw).standardizedFileURL.path
        guard raw.hasPrefix("/"), !path.contains(".wav"), isDirectory(path),
              FileManager.default.isWritableFile(atPath: path) else {
            throw ManagedCallFailure("RECORDING_PATH", "Choose an existing, writable absolute directory.")
        }
        return path
    }

    private func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    private func recordingPath(_ raw: String) throws -> String {
        let path = URL(fileURLWithPath: raw).standardizedFileURL
        let manager = FileManager.default
        guard raw.hasPrefix("/"), path.pathExtension.lowercased() == "wav",
              manager.isWritableFile(atPath: path.deletingLastPathComponent().path),
              !manager.fileExists(atPath: path.path),
              (try? manager.destinationOfSymbolicLink(atPath: path.path)) == nil else {
            throw ManagedCallFailure(
                "RECORDING_PATH", "Choose a new absolute WAV file in a writable directory.")
        }
        return path.path
    }

    // Claims the name so that nothing existing, links included, gets written.
    private func reserveRecording(_ path: String) throws {
        // A path armed for a call recording is taken although no file exists yet.
        let file = recordingPaths.values.contains(path)
            ? -1 : open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard file >= 0 else {
            throw ManagedCallFailure(
                "RECORDING_PATH", "Choose a new absolute WAV file in a writable directory.")
        }
        _ = close(file)
    }

    private func removeEmptyReservation(_ path: String) {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.uint64Value == 0 else { return }
        try? manager.removeItem(atPath: path)
    }

    private func isWaveFile(_ path: String) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.uint64Value > 44,
              let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return false }
        defer { try? file.close() }
        guard let signature = try? file.read(upToCount: 12), signature.count == 12 else { return false }
        return signature.prefix(4).elementsEqual("RIFF".utf8) &&
            signature.suffix(4).elementsEqual("WAVE".utf8)
    }

    private func string(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = args[key] as? String, !value.isEmpty, !value.utf8.contains(0) else {
            throw invalid(key)
        }
        return value
    }

    private func optionalString(_ args: [String: Any], _ key: String) throws -> String? {
        if args[key] == nil || args[key] is NSNull { return nil }
        return try string(args, key)
    }

    // A value that may hold spaces but no line breaks.
    private func line(_ args: [String: Any], _ key: String) throws -> String {
        let value = try string(args, key)
        guard !value.unicodeScalars.contains(where: { "\r\n".unicodeScalars.contains($0) }) else {
            throw invalid(key)
        }
        return value
    }

    // A value that goes into a SIP header or a server address.
    private func token(_ args: [String: Any], _ key: String) throws -> String {
        let value = try string(args, key)
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard value.rangeOfCharacter(from: forbidden) == nil else { throw invalid(key) }
        return value
    }

    private func invalid(_ arg: String) -> ManagedCallFailure {
        ManagedCallFailure("INVALID_ARGUMENT", "Missing or invalid \(arg).")
    }
}
