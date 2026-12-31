#include "../call_details.h"
#include "../conference_audio_summary.h"
#include "../managed_settings.h"
#include "../sip_contract.h"

#include <cstdlib>
#include <cstring>
#include <iostream>
#include <sstream>

using namespace linphone_sdk_flutter;

using linphone_sdk_flutter_linux::CallName;
using linphone_sdk_flutter_linux::IsSipUri;
using linphone_sdk_flutter_linux::RegistrationName;

void Check(bool condition, const char* name) {
  if (!condition) {
    std::cerr << "Failed: " << name << '\n';
    std::exit(1);
  }
}

bool Same(const char* actual, const char* expected) {
  return actual != nullptr && std::strcmp(actual, expected) == 0;
}

void TestCallDetails() {
  const auto held = [](LinphoneCallState state, std::optional<LinphoneMediaDirection> remote) {
    const auto value = IsHeldByRemote(state, remote);
    return value ? static_cast<int>(*value) : -1;
  };
  Check(held(LinphoneCallStatePausedByRemote, std::nullopt) == 1, "paused by the remote");
  Check(held(LinphoneCallStateStreamsRunning, LinphoneMediaDirectionSendRecv) == 0, "running");
  Check(held(LinphoneCallStateStreamsRunning, LinphoneMediaDirectionSendOnly) == 1, "send only");
  Check(held(LinphoneCallStateStreamsRunning, LinphoneMediaDirectionInactive) == 1, "inactive");
  Check(held(LinphoneCallStatePaused, LinphoneMediaDirectionRecvOnly) == 0, "local hold");
  Check(held(LinphoneCallStatePaused, LinphoneMediaDirectionInactive) == -1, "local or both hold");
  Check(held(LinphoneCallStatePaused, LinphoneMediaDirectionSendOnly) == 1, "both hold");
  Check(held(LinphoneCallStateOutgoingRinging, LinphoneMediaDirectionSendRecv) == -1, "no media yet");
  Check(held(LinphoneCallStateStreamsRunning, std::nullopt) == -1, "no remote media");
  Check(Same(ReasonName(LinphoneReasonBusy), "Busy"), "reason name");
  Check(Same(ReasonName(LinphoneReasonIOError), "IOError"), "IOError reason name");
  Check(Same(OutcomeName(LinphoneCallDeclinedElsewhere), "DeclinedElsewhere"), "outcome name");
  Check(SipResult{}.empty(), "empty result");
  Check(!SipResult{200, nullptr, 0}.empty(), "a success code is a result");
}

// A 16-bit mono PCM WAV file, or with another format tag or sample size.
std::optional<int> WavRate(uint16_t format = 1, uint16_t bits = 16, uint32_t data = 4) {
  std::string file = "RIFF";
  const auto put = [&](uint32_t value, int size) {
    for (int i = 0; i < size; ++i) file += static_cast<char>(value >> (8 * i) & 0xff);
  };
  put(36 + data, 4);
  file += "WAVEfmt ";
  put(16, 4);
  put(format, 2);
  put(1, 2);
  put(8000, 4);
  put(8000 * bits / 8, 4);
  put(bits / 8, 2);
  put(bits, 2);
  file += "data";
  put(data, 4);
  file += std::string(data, '\0');
  std::istringstream stream(file);
  return ReadWavSampleRate(stream);
}

void TestSettings() {
  Check(IsUserAgentToken("LabPhone") && IsUserAgentToken("1.0+2"), "user agent token");
  Check(!IsUserAgentToken("") && !IsUserAgentToken("a b") && !IsUserAgentToken("a\r\n"),
        "bad user agent token");
  Check(HasWavExtension("/a/b.WAV") && !HasWavExtension(".wav") && !HasWavExtension("a.mp3"),
        "wav extension");
  Check(WavRate() == 8000, "PCM WAV rate");
  Check(!WavRate(6) && !WavRate(1, 8) && !WavRate(1, 16, 0), "unplayable WAV");
  std::istringstream text("not a sound file, but long enough to be read");
  Check(!ReadWavSampleRate(text), "not a WAV file");
}

void TestAudioSummary() {
  AudioFaultCounter faults;
  faults.Count("Too much data in channel 2, 40 ms in excess dropped");
  faults.Count("Too much data in channel 0, 15 ms in excess dropped");
  faults.Count("Jitter buffer stays unconverged for one second, reset it.");
  faults.Count("Mixer: We are late of 90 miliseconds.");
  faults.Count("Mixer: We are late of 30 miliseconds.");
  faults.Count("unrelated");
  const auto counts = faults.Read();
  Check(counts.mixer_cuts == 2 && counts.mixer_cut_ms == 55 && counts.jitter_buffer_resets == 1 &&
            faults.WorstTickerDelayMs() == 90,
        "audio faults");

  ConferenceAudioMonitor monitor;
  monitor.Prepare();
  Check(!monitor.Read(), "no summary before a conference exists");
  monitor.Commit("first");
  monitor.AddLeg("a");
  monitor.AddLeg("b");
  monitor.AddLeg("a");
  LegStatistics leg;
  leg.loss_percent = 3;
  monitor.Sample(leg);
  leg.loss_percent = 1;
  leg.round_trip_ms = 20;
  monitor.Sample(leg);
  monitor.End();
  monitor.AddLeg("c");
  const auto ended = *monitor.Read();
  Check(ended.conference_id == "first" && ended.leg_count == 2, "summary ID and legs");
  Check(ended.worst_loss_percent == 3 && ended.worst_round_trip_ms == 20 &&
            !ended.worst_jitter_buffer_ms,
        "worst measured values");
  monitor.Prepare();
  Check(monitor.Read()->conference_id == "first", "a failed creation keeps the summary");
  monitor.Detach();
  Check(!monitor.Read(), "no summary after shutdown");
}

int main() {
  TestCallDetails();
  TestSettings();
  TestAudioSummary();
  Check(Same(RegistrationName(LinphoneRegistrationOk), "Ok"), "Registration Ok");
  Check(Same(RegistrationName(LinphoneRegistrationCleared), "Cleared"),
        "Registration Cleared");
  Check(Same(RegistrationName(LinphoneRegistrationFailed), "Failed"),
        "Registration Failed");
  Check(Same(CallName(LinphoneCallStateIncomingReceived), "IncomingReceived"),
        "IncomingReceived");
  Check(Same(CallName(LinphoneCallStateStreamsRunning), "StreamsRunning"),
        "StreamsRunning");
  Check(Same(CallName(LinphoneCallStateEnd), "End"), "End");
  Check(Same(CallName(LinphoneCallStateReleased), "Released"), "Released");
  Check(IsSipUri("sip:100@example.test"), "SIP identity");
  Check(IsSipUri("SIPS:example.test:5061"), "SIPS registrar");
  Check(!IsSipUri(nullptr), "null URI rejected");
  Check(!IsSipUri("sip:"), "missing target rejected");
  Check(!IsSipUri("mailto:100@example.test"), "non-SIP scheme rejected");
  Check(!IsSipUri("sip:foo\r\n@example.test"), "newline rejected");
  Check(!IsSipUri("sip: foo@example.test"), "whitespace rejected");
}
