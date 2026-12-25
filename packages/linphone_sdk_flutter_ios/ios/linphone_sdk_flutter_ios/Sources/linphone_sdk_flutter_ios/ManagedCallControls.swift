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
    ]

    private struct ConferenceSnapshot: Equatable {
        let id: String
        let state: String
        let joined: Bool
        let callIds: [String]

        var wire: [String: Any] {
            ["id": id, "state": state, "joined": joined, "callIds": callIds]
        }
    }

    var onEvent: (([String: Any]) -> Void)?
    private var ids: [OpaquePointer: String] = [:]
    private var deferredDeclines: Set<OpaquePointer> = []
    private var recordingPaths: [String: String] = [:]
    private var recordingCalls: Set<String> = []
    private var conference: (id: String, value: Conference)?
    private var reportedConference: ConferenceSnapshot?
    // Set only while the mixer of the current conference records.
    private var conferenceRecordingPath: String?
    private var doNotDisturb = false
    private var eventGeneration = 0

    private static let endingStates: [Call.State] = [.End, .Error, .Released]
    private static let incomingStates: [Call.State] = [.IncomingReceived, .IncomingEarlyMedia]
    private static let mergeableStates: [Call.State] = [.StreamsRunning, .Paused, .PausedByRemote]

    func configure(_ sdk: Core) {
        sdk.maxCalls = 8
        sdk.echoCancellerFilterName = Self.standaloneEchoCanceller
        applyDnd(sdk)
    }

    func reset() {
        eventGeneration += 1
        ids.removeAll()
        deferredDeclines.removeAll()
        recordingPaths.removeAll()
        recordingCalls.removeAll()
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
                        self.onEvent?(self.callEvent(id: id, state: "DndDeclineFailed", call: call))
                    }
                }
            }
            return
        }
        if Self.endingStates.contains(state) {
            if recordingCalls.remove(id) != nil {
                let path = recordingPaths[id]
                let token = eventGeneration
                // Native media teardown owns the recorder here. Inspect the
                // file after returning from the SDK notification.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.eventGeneration == token else { return }
                    let saved = path.map(self.isWrittenRecording) ?? false
                    self.onEvent?(["kind": "recording", "state": saved ? "Stopped" : "Failed", "callId": id])
                }
            }
            recordingPaths.removeValue(forKey: id)
        }
        onEvent?(callEvent(id: id, state: String(describing: state), call: call))
        if state == .Released {
            ids.removeValue(forKey: pointer)
            deferredDeclines.remove(pointer)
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
    }

    // Closes the mixer file, which is when the SDK writes the WAV header. Returns
    // nil when nothing records, so every teardown path can call it.
    @discardableResult
    func finishConferenceRecording() -> Bool? {
        guard let path = conferenceRecordingPath, let conference else { return nil }
        conferenceRecordingPath = nil
        // A torn down mixer has closed the file itself, so only the file counts.
        _ = conference.value.stopRecording()
        let saved = !conference.value.isRecording && isWrittenRecording(path)
        onEvent?(conferenceRecordingEvent(saved ? "Stopped" : "Failed", id: conference.id))
        return saved
    }

    func states(_ sdk: Core?) -> [[String: Any]] {
        var result = liveCalls(sdk).compactMap { call -> [String: Any]? in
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
        dial: (String, String?) throws -> Call,
        answer: (Call, String?) throws -> Void
    ) throws -> Any? {
        switch method {
        case "getManagedCapabilities":
            return ["multiCall", "recording", "doNotDisturb", "conference", "audioDevices", "transfer",
                    "conferencePresence", "conferenceRecording",
                    "conferenceStatistics"]
        case "getCalls":
            return try liveCalls(sdk).map { call in
                var snapshot = addressing(call)
                snapshot["id"] = try identify(call)
                snapshot["state"] = String(describing: call.state)
                snapshot["direction"] = call.dir == .Incoming ? "incoming" : "outgoing"
                snapshot["conferenceId"] = conferenceId(for: call)
                return snapshot
            }
        case "setDoNotDisturb":
            guard let enabled = args["enabled"] as? Bool else { throw invalid("enabled") }
            doNotDisturb = enabled
            if let sdk { applyDnd(sdk) }
        case "dialCall":
            let path = try optionalRecordingPath(args)
            let call = try dial(string(args, "uri"), path)
            let id = try identify(call)
            recordingPaths[id] = path
            return id
        case "answerCall":
            let id = try string(args, "callId")
            let call = try requireCall(id, sdk)
            guard Self.incomingStates.contains(call.state) else {
                throw ManagedCallFailure("CALL_NOT_RINGING", "There is no ringing call with that id.")
            }
            let path = try optionalRecordingPath(args)
            try answer(call, path)
            recordingPaths[id] = path
        case "rejectCall":
            let call = try requireCall(string(args, "callId"), sdk)
            guard Self.incomingStates.contains(call.state) else {
                throw ManagedCallFailure("CALL_NOT_RINGING", "There is no ringing call with that id.")
            }
            try call.decline(reason: .Declined)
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
            onEvent?(["kind": "recording", "state": "Started", "callId": id])
        case "stopRecording":
            let id = try string(args, "callId")
            let call = try requireCall(id, sdk)
            guard recordingCalls.contains(id), let path = recordingPaths[id] else {
                throw ManagedCallFailure("RECORDING_NOT_ACTIVE", "This call is not recording.")
            }
            call.stopRecording()
            if !call.isRecording { recordingCalls.remove(id) }
            let saved = !call.isRecording && isWrittenRecording(path)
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
            guard merge(calls, into: value) else {
                // Keep the ID of a mixer that still has calls visible to the app.
                if let snapshot = conferenceSnapshot(sdk), !snapshot.callIds.isEmpty {
                    reportedConference = snapshot
                    onEvent?(conferenceEvent(snapshot, state: "RollbackFailed"))
                }
                throw ManagedCallFailure("CONFERENCE_FAILED", "Liblinphone could not merge all selected calls.")
            }
            syncConference(sdk)
            return id
        case "addConferenceCall":
            let target = try requireActiveConference(args)
            let call = try mergeableCall(string(args, "callId"), sdk)
            try requireDistinctRemote(call, from: conferenceCalls(sdk)[...])
            try requireCurrentCallNotRecording(sdk)
            try withMixerEchoCanceller(target) { try target.addParticipant(call: call) }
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
        case "getConferenceStatistics":
            let target = try requireConference(args)
            guard let sdk else { throw ManagedCallFailure("NOT_READY", "Start the managed Core first.") }
            return try conferenceStatistics(target, id: string(args, "conferenceId"), sdk: sdk)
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
                 "canPlay": device.hasCapability(capability: .CapabilityPlay)] as [String: Any]
            }
        case "setAudioDevices":
            guard let sdk else { throw ManagedCallFailure("NOT_READY", "Start the managed Core first.") }
            let input = try resolveDevice(args, key: "inputId", core: sdk, capability: .CapabilityRecord)
            let output = try resolveDevice(args, key: "outputId", core: sdk, capability: .CapabilityPlay)
            if let input {
                sdk.defaultInputAudioDevice = input
                sdk.inputAudioDevice = input
            }
            if let output {
                sdk.defaultOutputAudioDevice = output
                sdk.outputAudioDevice = output
            }
        default:
            throw ManagedCallFailure("UNSUPPORTED", "Unsupported managed SDK operation.")
        }
        return nil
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
        return event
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

    private func finite(_ value: Float) -> Double? {
        value.isFinite ? Double(value) : nil
    }

    private func conferenceSnapshot(_ sdk: Core?, state: Conference.State? = nil) -> ConferenceSnapshot? {
        guard let conference else { return nil }
        return ConferenceSnapshot(
            id: conference.id,
            state: String(describing: state ?? conference.value.state),
            joined: conference.value.isIn,
            callIds: conferenceCalls(sdk).compactMap { try? identify($0) })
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
        onEvent?(conferenceEvent(snapshot, state: snapshot.state))
    }

    // Reports membership and joined changes, which have no SDK state callback.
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

    private func optionalRecordingPath(_ args: [String: Any]) throws -> String? {
        if args["recordFilePath"] == nil || args["recordFilePath"] is NSNull { return nil }
        return try recordingPath(string(args, "recordFilePath"))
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

    private func isWrittenRecording(_ path: String) -> Bool {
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

    private func invalid(_ arg: String) -> ManagedCallFailure {
        ManagedCallFailure("INVALID_ARGUMENT", "Missing or invalid \(arg).")
    }
}
