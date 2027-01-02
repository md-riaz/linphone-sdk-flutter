#include "../call_details.h"
#include "../conference_audio_summary.h"
#include "../log_relay.h"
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
  Check(!SipResult{200, nullptr, 0, {}}.empty(), "a success code is a result");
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

void TestTextRules() {
  Check(RedactLog("To: <sip:a@b>\r\nAuthorization: Digest username=\"u\", response=\"f00\"\r\n"
                  " nonce=\"n\"\r\n\tcnonce=\"c\"\r\nVia: x\r\n") ==
            "To: <sip:a@b>\r\nAuthorization:<removed>\r\nVia: x\r\n",
        "authorization and its continuation lines");
  Check(RedactLog("PROXY-AUTHORIZATION : Digest x\n") == "PROXY-AUTHORIZATION :<removed>\n",
        "proxy authorization");
  Check(RedactLog("[proxy-authorization:secret") == "[proxy-authorization:<removed>",
        "authorization inside a line");
  Check(RedactLog("authorization failed") == "authorization failed", "no header");
  Check(RedactLog("a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:abc\r\na=rtpmap:0 PCMU\r\n") ==
            "a=crypto:<removed>\r\na=rtpmap:0 PCMU\r\n",
        "SDES key");
  Check(RedactLog("key inline:abc|2^31") == "key inline:<removed>", "inline key");

  Check(CleanUtf8("a\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80") ==
            "a\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80",
        "valid UTF-8");
  Check(CleanUtf8("\xff\xc3") == "\xef\xbf\xbd\xef\xbf\xbd", "broken UTF-8");
  Check(CleanUtf8("\xed\xa0\x80").size() == 9 && CleanUtf8(std::string_view("\0", 1)).size() == 3,
        "surrogate and zero byte");

  const auto fault = [](const char* line) {
    const auto found = ParseAudioFault(line);
    if (!found) return std::string("none");
    return std::string(found->input ? "input " : "output ") + found->code;
  };
  Check(fault("mswasapi: Could not initialize the MSWASAPI audio output interface [0x8889000A]") ==
            "output 0x8889000A",
        "initialize fault");
  Check(fault("mswasapi: Could not start MSWASAPI audio input interface [0x88890008]") ==
            "input 0x88890008",
        "start fault");
  Check(fault("mswasapi: Could not async activate the MSWASAPI audio input [0x80070005]") ==
            "input 0x80070005",
        "async activate fault");
  Check(fault("mswasapi: Could not activate the MSWASAPI audio output interface [0x80004005]") ==
            "output 0x80004005",
        "activate fault");
  Check(fault("mswasapi: Could not get buffer size for the MSWASAPI audio input interface "
              "[0x1]") == "input 0x1",
        "buffer size fault");
  Check(fault("mswasapi: Could not get service from the MSWASAPI audio output interface [0x2]") ==
            "output 0x2",
        "service fault");
  Check(fault("mswasapi: Audio format not supported by the MSWASAPI audio inputinterface [0x3]") ==
            "input 0x3",
        "format fault");
  Check(fault("mswasapi: failed to initialize output.") == "output ", "fault without a code");
  Check(fault("mswasapi: Could not get volume control service from the MSWASAPI audio output "
              "interface [0x4]") == "none" &&
            fault("Could not start MSWASAPI audio input interface [0x5]") == "none",
        "not a device fault");

  AudioFaultThrottle throttle;
  Check(throttle.Allow(true, 0) && !throttle.Allow(true, 29999) && throttle.Allow(false, 1) &&
            throttle.Allow(true, 30000),
        "one fault per direction in 30 s");

  LogQueue queue;
  for (int i = 0; i < 1005; ++i) queue.Push({LogLevel::kInfo, "d", std::to_string(i), i});
  const auto first = queue.Take(3);
  Check(first.size() == 3 && first[0].level == LogLevel::kWarning &&
            first[0].message == "5 log entries were dropped." && first[1].message == "5",
        "dropped entries are counted");
  Check(queue.Take(2000).size() == 998 && queue.Take(1).empty(), "the newest 1000 are kept");

  Check(IsExtraHeader("X-Trace", "a b") && IsExtraHeader("P-Asserted-Identity", "") &&
            !IsExtraHeader("From", "x") && !IsExtraHeader("m", "x") &&
            !IsExtraHeader("call-ID", "x") && !IsExtraHeader("X:Y", "x") &&
            !IsExtraHeader("", "x") && !IsExtraHeader("X-A", "a\r\nVia: b") &&
            !IsExtraHeader("X-A", std::string_view("a\0b", 3)),
        "extra headers");
  Check(IsProxyUri("sip:proxy.example.test;transport=tcp") && IsProxyUri("SIPS:a@b:5061") &&
            !IsProxyUri("proxy.example.test") && !IsProxyUri("sip:a b") &&
            !IsProxyUri("<sip:a>"),
        "proxy URI");
  Check(IsTurnHost("turn.example.test") && IsTurnHost("192.0.2.1") && !IsTurnHost("a:1") &&
            !IsTurnHost(""),
        "TURN host");

  SpeakerDetector<int> speakers;
  Check(!speakers.Update(1, -60, 0) && speakers.Update(1, -20, 200) &&
            speakers.Update(1, -60, 700) && !speakers.Update(1, -60, 800),
        "speaking holds for 600 ms");

  LogRelay relay;
  relay.Attach();
  relay.SetLevel(LogLevel::kWarning);
  bctbx_log("liblinphone", BCTBX_LOG_WARNING, "Authorization: Digest %s", "secret");
  bctbx_log("liblinphone", BCTBX_LOG_MESSAGE, "too verbose");
  const auto logs = relay.TakeLogs(10);
  Check(logs.size() == 1 && logs[0].message == "Authorization:<removed>" &&
            logs[0].domain == "liblinphone" && logs[0].level == LogLevel::kWarning,
        "relayed log");
  relay.SetLevel(std::nullopt);
  const auto console = [] {
    return bctbx_log_handler_get_user_data(
        static_cast<const bctbx_log_handler_t*>(bctbx_get_log_handlers()->data));
  };
  void* const output = console();
  const auto mask = bctbx_get_log_level_mask("liblinphone");
  relay.SetLevel(LogLevel::kDebug);
  Check((bctbx_get_log_level_mask("liblinphone") & BCTBX_LOG_DEBUG) != 0 && console() != output,
        "debug logs with a quiet console");
  bctbx_log("liblinphone", BCTBX_LOG_MESSAGE, "not for the console");
  relay.SetLevel(std::nullopt);
  Check(bctbx_get_log_level_mask("liblinphone") == mask && console() == output,
        "the SDK mask and console are restored");
  bctbx_log("liblinphone", BCTBX_LOG_ERROR, "off");
  bctbx_log("mediastreamer", BCTBX_LOG_ERROR, "mswasapi: failed to initialize input.");
  Check(relay.TakeLogs(10).empty() && relay.TakeAudioFaults().size() == 1,
        "audio faults without logs");
}

int main() {
  TestCallDetails();
  TestSettings();
  TestAudioSummary();
  TestTextRules();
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
