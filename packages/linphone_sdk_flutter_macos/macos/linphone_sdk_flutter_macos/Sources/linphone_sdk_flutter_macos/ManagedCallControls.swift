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
        "removeConferenceCall", "endConference", "getAudioDevices", "setAudioDevices",
        "transferCall", "transferCallToCall",
    ]

    var onEvent: (([String: Any]) -> Void)?
    private var ids: [OpaquePointer: String] = [:]
    private var deferredDeclines: Set<OpaquePointer> = []
    private var recordingPaths: [String: String] = [:]
    private var recordingCalls: Set<String> = []
    private var conference: (id: String, value: Conference)?
    private var doNotDisturb = false
    private var eventGeneration = 0

    private static let endingStates: [Call.State] = [.End, .Error, .Released]
    private static let incomingStates: [Call.State] = [.IncomingReceived, .IncomingEarlyMedia]
    private static let mergeableStates: [Call.State] = [.StreamsRunning, .Paused, .PausedByRemote]

    func configure(_ sdk: Core) {
        sdk.maxCalls = 8
        applyDnd(sdk)
    }

    func reset() {
        eventGeneration += 1
        ids.removeAll()
        deferredDeclines.removeAll()
        recordingPaths.removeAll()
        recordingCalls.removeAll()
        conference = nil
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
    }

    func conferenceState(_ changed: Conference, _ state: Conference.State) {
        guard let conference, conference.value.getCobject == changed.getCobject else { return }
        emitConference(conference.id, state)
        if [.Terminated, .Deleted, .CreationFailed].contains(state) {
            self.conference = nil
        }
    }

    func states(_ sdk: Core?) -> [[String: Any]] {
        var result = liveCalls(sdk).compactMap { call -> [String: Any]? in
            guard let id = try? identify(call) else { return nil }
            return callEvent(id: id, state: String(describing: call.state), call: call)
        }
        if let conference {
            result.append(
                ["kind": "conference", "state": String(describing: conference.value.state),
                 "conferenceId": conference.id])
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
            return ["multiCall", "recording", "doNotDisturb", "conference", "audioDevices", "transfer"]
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
        case "createConference":
            guard let sdk, let callIds = args["callIds"] as? [String],
                  callIds.count >= 2, Set(callIds).count == callIds.count else {
                throw invalid("callIds")
            }
            guard conference == nil else {
                throw ManagedCallFailure("CONFERENCE_ACTIVE", "Only one local conference is managed.")
            }
            let calls = try callIds.map { try mergeableCall($0, sdk) }
            let params = try sdk.createConferenceParams(conference: nil)
            params.audioEnabled = true
            params.videoEnabled = false
            params.chatEnabled = false
            params.localParticipantEnabled = true
            params.conferenceFactoryAddress = nil
            let value = try sdk.createConferenceWithParams(params: params)
            let id = UUID().uuidString
            conference = (id, value)
            do {
                try value.addParticipants(calls: calls)
            } catch {
                // Do not terminate live legs to roll back a partially accepted merge.
                onEvent?(["kind": "conference", "state": "OperationFailed", "conferenceId": id])
                throw error
            }
            emitConference(id, value.state)
            return id
        case "addConferenceCall":
            let target = try requireConference(args)
            try target.addParticipant(call: mergeableCall(string(args, "callId"), sdk))
        case "removeConferenceCall":
            let target = try requireConference(args)
            let call = try requireCall(string(args, "callId"), sdk)
            guard call.conference?.getCobject == target.getCobject else {
                throw ManagedCallFailure("CALL_NOT_IN_CONFERENCE", "This call is not in that conference.")
            }
            try target.removeParticipant(call: call)
        case "endConference":
            let target = try requireConference(args)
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

    private func emitConference(_ id: String, _ state: Conference.State) {
        onEvent?(["kind": "conference", "state": String(describing: state), "conferenceId": id])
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
