// Checks local_conference.h against the real SDK: one host Core and three peer
// Cores in this process call each other over loopback. Each peer plays its own
// tone and records what it hears. Run through verify_local_conference.sh, which
// provides virtual audio devices for the host.
#include "../linux/local_conference.h"
#include "loopback.h"

namespace sdk = linphone_sdk_flutter;

namespace {

struct Peer {
  const char* name;
  int port;
  double tone;
  LinphoneCore* core = nullptr;
  LinphoneCall* host_leg = nullptr;  // The host's call to this peer.
  std::string heard = {};
};

std::string work;
LinphoneCore* host = nullptr;
std::vector<Peer> peers{{"anna", 25071, 500}, {"ben", 25072, 700}, {"cleo", 25073, 900}};

uint32_t Rate(const Peer& peer) {
  auto* codec = linphone_call_params_get_used_audio_payload_type(linphone_call_get_current_params(peer.host_leg));
  return codec ? static_cast<uint32_t>(linphone_payload_type_get_clock_rate(codec)) : 0;
}

long long RecordedBytes(const Peer& peer) {
  std::ifstream in(peer.heard, std::ios::binary | std::ios::ate);
  return in ? static_cast<long long>(in.tellg()) : 0;
}

// The SDK writes recordings late and in blocks, so sound that must arrive is
// polled, and silence is judged only on audio that is certainly new.
void CheckHears(const Peer& peer, double frequency, const std::string& who) {
  double level = 0;
  const bool heard = Eventually([&] { return (level = Level(peer.heard, frequency, Rate(peer))) > 1000; });
  char detail[96];
  std::snprintf(detail, sizeof detail, " (level %.0f, rate %u, %lld bytes)", level, Rate(peer), RecordedBytes(peer));
  Check(heard, std::string(peer.name) + " hears " + who + detail);
}

void CheckSilent(const Peer& peer, double frequency, const std::string& who) {
  const auto before = RecordedBytes(peer);
  // Three seconds of new 16-bit audio.
  if (!Eventually([&] { return Rate(peer) && RecordedBytes(peer) - before > 6LL * Rate(peer); })) Fail("record new audio");
  const double level = Level(peer.heard, frequency, Rate(peer));
  char detail[64];
  std::snprintf(detail, sizeof detail, " (level %.0f)", level);
  Check(level < 100, std::string(peer.name) + " does not hear " + who + detail);
}

void RegisterHost() {
  auto* params = linphone_core_create_account_params(host);
  auto* identity = linphone_factory_create_address(linphone_factory_get(), "sip:host@127.0.0.2");
  const auto uri = "sip:127.0.0.2:" + std::to_string(kRegistrarPort);
  auto* server = linphone_factory_create_address(linphone_factory_get(), uri.c_str());
  linphone_account_params_set_identity_address(params, identity);
  linphone_account_params_set_server_address(params, server);
  linphone_account_params_enable_register(params, TRUE);
  auto* account = linphone_core_create_account(host, params);
  linphone_core_add_account(host, account);
  linphone_core_set_default_account(host, account);
  linphone_account_unref(account);
  linphone_address_unref(server);
  linphone_address_unref(identity);
  linphone_account_params_unref(params);
  if (!Eventually([] {
        return linphone_account_get_state(linphone_core_get_default_account(host)) == LinphoneRegistrationOk;
      })) {
    Fail("register the host");
  }
}

LinphoneCallState State(const Peer& peer) { return linphone_call_get_state(peer.host_leg); }
bool Running(const Peer& peer) { return State(peer) == LinphoneCallStateStreamsRunning; }

void Dial(Peer& peer) {
  const auto uri = "sip:" + std::string(peer.name) + "@127.0.0.1:" + std::to_string(peer.port);
  auto* address = linphone_factory_create_address(linphone_factory_get(), uri.c_str());
  auto* params = linphone_core_create_call_params(host, nullptr);
  auto* call = linphone_core_invite_address_with_params(host, address, params);
  linphone_call_params_unref(params);
  linphone_address_unref(address);
  if (!call) Fail("dial " + uri);
  if (peer.host_leg) linphone_call_unref(peer.host_leg);
  peer.host_leg = linphone_call_ref(call);
}

void DialAndWait(Peer& peer) {
  Dial(peer);
  if (!Eventually([&] { return Running(peer); })) Fail(std::string("connect ") + peer.name);
}

std::vector<LinphoneCall*> Members(LinphoneConference* conference) {
  return sdk::ReadLocalConference(host, conference).calls;
}

void HangUpAll() {
  linphone_core_terminate_all_calls(host);
  if (!Eventually([] { return linphone_core_get_calls_nb(host) == 0; })) Fail("clean up calls");
}

LinphoneConference* Merge(const std::vector<LinphoneCall*>& legs) {
  auto* conference = sdk::CreateLocalConference(host);
  if (!conference || !sdk::MergeCalls(conference, legs)) Fail("merge calls");
  if (!Eventually([&] {
        for (auto* leg : legs) {
          if (linphone_call_get_state(leg) != LinphoneCallStateStreamsRunning) return false;
        }
        return linphone_conference_get_state(conference) == LinphoneConferenceStateCreated;
      })) {
    Fail("conference legs running");
  }
  return conference;
}

void TestLeaveAndRejoin() {
  auto &anna = peers[0], &ben = peers[1], &cleo = peers[2];
  DialAndWait(anna);
  DialAndWait(ben);
  auto* conference = Merge({anna.host_leg, ben.host_leg});
  Check(linphone_conference_is_in(conference) && Members(conference).size() == 2, "merge joins the host and both calls");
  CheckHears(anna, ben.tone, "ben");
  CheckHears(ben, anna.tone, "anna");
  CheckHears(anna, kHostTone, "the host");

  Check(sdk::LeaveLocalMixer(conference) && sdk::LeaveLocalMixer(conference), "leave, twice");
  Check(Members(conference).size() == 2 && Running(anna) && Running(ben) &&
            linphone_conference_get_state(conference) == LinphoneConferenceStateCreated,
        "both calls keep running after leaving");
  CheckSilent(anna, kHostTone, "the host");
  CheckHears(anna, ben.tone, "ben");
  CheckHears(ben, anna.tone, "anna");

  // A failed consultation call, then a real one.
  auto* address = linphone_factory_create_address(linphone_factory_get(), "sip:nobody@127.0.0.1:25999");
  auto* nobody = linphone_call_ref(linphone_core_invite_address(host, address));
  linphone_address_unref(address);
  Check(!sdk::JoinLocalMixer(conference), "rejoin is refused while a call is being set up");
  linphone_call_terminate(nobody);
  Check(Eventually([&] { return sdk::IsEndedCallState(linphone_call_get_state(nobody)); }), "consultation call ends");
  linphone_call_unref(nobody);
  Check(sdk::JoinLocalMixer(conference), "rejoin after a failed consultation call");
  CheckHears(anna, kHostTone, "the host again");

  DialAndWait(cleo);
  Check(!linphone_conference_is_in(conference) && Members(conference).size() == 2,
        "dialing another call leaves the mixer by itself");
  CheckHears(cleo, kHostTone, "the host");
  CheckSilent(anna, cleo.tone, "the consultation call");
  Check(sdk::JoinLocalMixer(conference), "rejoin with a running consultation call");
  Check(Eventually([&] { return State(cleo) == LinphoneCallStatePaused; }), "the consultation call is held");

  // Merge the held call while parked: the SDK alone does not rejoin here.
  Check(sdk::LeaveLocalMixer(conference), "leave again");
  Check(sdk::AddConferenceCall(conference, cleo.host_leg), "add the held third call");
  Check(sdk::JoinLocalMixer(conference), "rejoin with three calls");
  Check(Eventually([&] { return Running(cleo) && Members(conference).size() == 3; }), "three calls are members");
  CheckHears(anna, cleo.tone, "cleo");
  CheckHears(cleo, ben.tone, "ben");
  CheckHears(cleo, kHostTone, "the host");

  Check(sdk::RemoveConferenceCall(conference, cleo.host_leg), "remove the third call");
  Check(Eventually([&] { return State(cleo) == LinphoneCallStatePaused; }) && Members(conference).size() == 2,
        "the removed call is held, not ended");
  linphone_call_terminate(ben.host_leg);
  Check(Eventually([&] { return Members(conference).size() == 1; }), "one call is left after a hang-up");
  Pump(1500);
  Check(linphone_conference_is_in(conference) && Running(anna) &&
            linphone_conference_get_state(conference) == LinphoneConferenceStateCreated,
        "the conference survives with one call");
  Check(sdk::RemoveConferenceCall(conference, anna.host_leg), "remove the last call");
  Check(Eventually([&] {
          const auto state = linphone_conference_get_state(conference);
          return state == LinphoneConferenceStateTerminated || state == LinphoneConferenceStateDeleted;
        }), "the empty conference ends");
  Check(Eventually([&] { return State(anna) == LinphoneCallStatePaused; }), "the last call is held, not ended");
  linphone_conference_unref(conference);
  HangUpAll();
}

// Checks a finished mixed recording: a complete header, then who is audible in
// one second of audio that starts at `second`.
struct Heard {
  bool anna, ben, host;
};

void CheckRecording(const std::string& path, double second, Heard expected, const std::string& what) {
  std::ifstream in(path, std::ios::binary);
  const std::string wav((std::istreambuf_iterator<char>(in)), {});
  const auto field = [&](size_t offset) {
    uint32_t value = 0;
    if (wav.size() >= offset + 4) std::memcpy(&value, wav.data() + offset, 4);
    return value;
  };
  const uint32_t rate = field(24);
  // The SDK writes the header over the first samples, so the data size in it
  // is the size of the whole file: 44 bytes too large.
  Check(wav.compare(0, 4, "RIFF") == 0 && wav.compare(8, 4, "WAVE") == 0 && rate == 16000 &&
            field(40) == wav.size(),
        what + ": closed WAV with a complete header");
  const size_t first = 44 + static_cast<size_t>(second * rate) * 2;
  if (wav.size() < first + rate * 2) Fail(what + ": recording is too short");
  const std::string part = path + ".part";
  std::ofstream(part, std::ios::binary) << wav.substr(0, 44) << wav.substr(first, rate * 2);
  const double anna = Level(part, peers[0].tone, rate), ben = Level(part, peers[1].tone, rate),
               local = Level(part, kHostTone, rate);
  char detail[96];
  std::snprintf(detail, sizeof detail, " (anna %.0f, ben %.0f, host %.0f)", anna, ben, local);
  const auto matches = [](double level, bool audible) { return audible ? level > 1000 : level < 100; };
  Check(matches(anna, expected.anna) && matches(ben, expected.ben) && matches(local, expected.host),
        what + ": expected voices" + detail);
}

std::string finish_on_end;

void OnConferenceState(LinphoneCore*, LinphoneConference* conference, LinphoneConferenceState state) {
  // Adapters finish a recording here when the SDK ends the conference.
  if (finish_on_end.empty() || state == LinphoneConferenceStateCreated) return;
  sdk::StopConferenceRecorder(conference);
  const std::string path = std::move(finish_on_end);
  finish_on_end.clear();
  CheckRecording(path, 1, {true, false, true}, "recording when the last call hangs up");
}

void TestRecording() {
  auto &anna = peers[0], &ben = peers[1];
  DialAndWait(anna);
  DialAndWait(ben);
  auto* conference = Merge({anna.host_leg, ben.host_leg});
  CheckHears(anna, ben.tone, "ben");
  const std::string through = work + "/through.wav", parked = work + "/parked.wav", last = work + "/last.wav";
  std::ofstream(through).close();  // Adapters reserve an empty file.
  Check(sdk::StartConferenceRecorder(conference, through.c_str()), "start recording");
  Pump(3000);
  sdk::LeaveLocalMixer(conference);
  Pump(3000);
  Check(sdk::JoinLocalMixer(conference), "rejoin while recording");
  Pump(3000);
  Check(sdk::RemoveConferenceCall(conference, ben.host_leg), "remove a call while recording");
  Pump(3000);
  Check(linphone_conference_is_recording(conference), "the recorder is still running");
  sdk::StopConferenceRecorder(conference);
  Check(!linphone_conference_is_recording(conference), "stop recording");
  CheckRecording(through, 1.2, {true, true, true}, "recording while joined");
  CheckRecording(through, 4.2, {true, true, false}, "recording after leaving");
  CheckRecording(through, 7.2, {true, true, true}, "recording after rejoining");
  CheckRecording(through, 10.5, {true, false, true}, "recording after removing a call");

  sdk::LeaveLocalMixer(conference);
  Check(sdk::StartConferenceRecorder(conference, parked.c_str()), "start a second recording while parked");
  Pump(2500);
  sdk::StopConferenceRecorder(conference);
  CheckRecording(parked, 1, {true, false, false}, "recording while parked");

  Check(sdk::JoinLocalMixer(conference), "rejoin");
  const std::string missing = work + "/missing/file.wav";
  sdk::StartConferenceRecorder(conference, missing.c_str());
  Pump(300);
  sdk::StopConferenceRecorder(conference);
  Check(!std::ifstream(missing).good() && !linphone_conference_is_recording(conference),
        "an unwritable path leaves no recorder behind");

  Check(sdk::StartConferenceRecorder(conference, last.c_str()), "start a third recording");
  Pump(2500);
  auto* callbacks = linphone_factory_create_core_cbs(linphone_factory_get());
  linphone_core_cbs_set_conference_state_changed(callbacks, &OnConferenceState);
  linphone_core_add_callbacks(host, callbacks);
  finish_on_end = last;
  linphone_call_terminate(anna.host_leg);
  Check(Eventually([] { return finish_on_end.empty(); }), "the SDK ends the conference with its last call");
  linphone_core_remove_callbacks(host, callbacks);
  linphone_core_cbs_unref(callbacks);
  linphone_conference_unref(conference);
  HangUpAll();
}

// What an adapter's mute switches does not stay on a leg after it leaves.
void TestCoreMicrophoneSwitch() {
  auto &anna = peers[0], &ben = peers[1];
  DialAndWait(anna);
  DialAndWait(ben);
  auto* conference = Merge({anna.host_leg, ben.host_leg});
  Check(sdk::SetMixerMicrophoneMuted(conference, true), "mute the host in the mixer");
  sdk::SetCoreMicrophoneEnabled(host, conference, false);
  sdk::SetCoreMicrophoneEnabled(host, conference, true);
  Check(!linphone_call_get_microphone_muted(anna.host_leg) && !linphone_call_get_microphone_muted(ben.host_leg),
        "the Core switch leaves the legs unmuted");
  Check(sdk::RemoveConferenceCall(conference, ben.host_leg), "remove one call");
  Check(Eventually([&] { return State(ben) == LinphoneCallStatePaused; }), "it is held");
  sdk::LeaveLocalMixer(conference);
  linphone_call_resume(ben.host_leg);
  Check(Eventually([&] { return Running(ben); }), "resume it");
  CheckHears(ben, kHostTone, "the host");
  linphone_conference_terminate(conference);
  linphone_conference_unref(conference);
  HangUpAll();
}

// Statistics are empty before media flows and plausible afterwards.
void TestStatistics() {
  auto &anna = peers[0], &ben = peers[1];
  auto* address = linphone_factory_create_address(linphone_factory_get(), "sip:nobody@127.0.0.1:25999");
  auto* unanswered = linphone_call_ref(linphone_core_invite_address(host, address));
  linphone_address_unref(address);
  const auto nothing = sdk::ReadLegStatistics(unanswered);
  Check(!nothing.packets_lost && !nothing.loss_percent && !nothing.round_trip_ms && !nothing.jitter_buffer_ms &&
            !nothing.receive_kbps && !nothing.send_kbps && !nothing.remote_loss_percent,
        "an unanswered call has no measurements");
  linphone_call_terminate(unanswered);
  Eventually([&] { return sdk::IsEndedCallState(linphone_call_get_state(unanswered)); });
  linphone_call_unref(unanswered);

  DialAndWait(anna);
  DialAndWait(ben);
  auto* conference = Merge({anna.host_leg, ben.host_leg});
  Check(sdk::AudioRouteName(linphone_conference_get_input_audio_device(conference)) &&
            sdk::AudioRouteName(linphone_conference_get_output_audio_device(conference)),
        "a joined conference has audio routes");
  for (auto* peer : {&anna, &ben}) {
    Check(Eventually([&] {
            const auto leg = sdk::ReadLegStatistics(peer->host_leg);
            return leg.round_trip_ms && leg.jitter_buffer_ms && leg.remote_loss_percent && leg.receive_kbps > 1.0;
          }), "RTCP reports fill in the measurements");
    const auto leg = sdk::ReadLegStatistics(peer->host_leg);
    std::printf("    %s %lld Hz, sent %lld, received %lld, lost %lld, late %lld, loss %.1f%%, late %.1f%%, "
                "remote loss %.1f%%, round trip %.2f ms, jitter buffer %.1f ms, %.1f/%.1f kbit/s\n",
                leg.codec.c_str(), static_cast<long long>(leg.clock_rate_hz.value_or(-1)),
                static_cast<long long>(*leg.packets_sent), static_cast<long long>(*leg.packets_received),
                static_cast<long long>(*leg.packets_lost), static_cast<long long>(*leg.packets_late),
                *leg.loss_percent, *leg.late_percent, *leg.remote_loss_percent, *leg.round_trip_ms,
                *leg.jitter_buffer_ms, *leg.receive_kbps, *leg.send_kbps);
    Check(!leg.codec.empty() && leg.clock_rate_hz && *leg.packets_sent > 0 && *leg.packets_received > 0 &&
              *leg.round_trip_ms < 1000 && *leg.jitter_buffer_ms < 1000 && *leg.receive_kbps < 1000 &&
              *leg.send_kbps > 1 && *leg.send_kbps < 1000 && *leg.loss_percent >= 0 && *leg.loss_percent <= 100,
          "the values are plausible in the documented units");
  }
  sdk::LeaveLocalMixer(conference);
  Check(!sdk::AudioRouteName(linphone_conference_get_input_audio_device(conference)),
        "there is no audio route after leaving");
  const auto before = *sdk::ReadLegStatistics(anna.host_leg).packets_received;
  Pump(1000);
  Check(*sdk::ReadLegStatistics(anna.host_leg).packets_received > before, "legs still count after leaving");
  linphone_conference_unref(conference);
  HangUpAll();
}

// The log is the only place that shows which canceller a stream really uses.
// Host streams only: the peers never enable echo cancellation.
// A canceller also starts again whenever the mixer changes, so count the first
// start after the SDK sets the delay, which it does once per stream.
int speex_streams = 0, webrtc_streams = 0;
bool new_stream = false;

void CountCancellers(LinphoneLoggingService*, const char*, LinphoneLogLevel, const char* message) {
  if (std::strstr(message, "Setting echo canceller delay with value")) new_stream = true;
  const bool speex = std::strstr(message, "Initializing speex echo canceler") != nullptr;
  const bool webrtc = std::strstr(message, "initializing echo canceler 3") != nullptr;
  if (!new_stream || (!speex && !webrtc)) return;
  new_stream = false;
  ++(speex ? speex_streams : webrtc_streams);
}

void CheckCancellers(int speex, int webrtc, const std::string& what) {
  Pump(500);
  std::printf("    new streams with Speex %d, WebRTC %d\n", speex_streams, webrtc_streams);
  Check(speex_streams == speex && webrtc_streams == webrtc, what);
  Check(std::strcmp(linphone_core_get_echo_canceller_filter_name(host), sdk::kStandaloneEchoCanceller) == 0,
        "Speex is selected for the next stream");
  speex_streams = webrtc_streams = 0;
}

void OfferOnly(const std::string& codec) {
  auto* types = linphone_core_get_audio_payload_types(host);
  for (auto* entry = types; entry; entry = entry->next) {
    auto* type = static_cast<LinphonePayloadType*>(entry->data);
    linphone_payload_type_enable(type, codec.empty() || codec == linphone_payload_type_get_mime_type(type));
  }
  bctbx_list_free_with_data(types, [](void* type) {
    linphone_payload_type_unref(static_cast<LinphonePayloadType*>(type));
  });
}

void TestEchoCancellers(const std::string& codec) {
  auto &anna = peers[0], &ben = peers[1], &cleo = peers[2];
  const bool webrtc = linphone_core_is_media_filter_supported(host, sdk::kMixerEchoCanceller);
  const auto mixer = [&](const std::string& what) {
    CheckCancellers(webrtc ? 0 : 1, webrtc ? 1 : 0, codec + ": " + what);
  };
  OfferOnly(codec);
  linphone_core_enable_echo_cancellation(host, TRUE);
  speex_streams = webrtc_streams = 0;
  DialAndWait(anna);
  CheckCancellers(1, 0, codec + ": a standalone call uses Speex");
  DialAndWait(ben);
  CheckCancellers(1, 0, codec + ": so does a second one");
  auto* conference = Merge({anna.host_leg, ben.host_leg});
  mixer("the mixer has its own canceller");
  sdk::LeaveLocalMixer(conference);
  DialAndWait(cleo);
  CheckCancellers(1, 0, codec + ": a call beside the conference uses Speex");
  Check(sdk::JoinLocalMixer(conference), "rejoin");
  mixer("rejoining uses the mixer's canceller");
  Check(sdk::AddConferenceCall(conference, cleo.host_leg), "add the third call");
  Check(Eventually([&] { return Running(cleo) && Members(conference).size() == 3; }), "three members");
  CheckCancellers(0, 0, codec + ": adding a call while joined keeps the mixer's stream");
  Check(sdk::RemoveConferenceCall(conference, cleo.host_leg), "remove the third call");
  Check(Eventually([&] { return State(cleo) == LinphoneCallStatePaused; }), "it is held");
  sdk::LeaveLocalMixer(conference);
  linphone_call_resume(cleo.host_leg);
  Check(Eventually([&] { return Running(cleo); }), "resume it");
  CheckCancellers(1, 0, codec + ": a former leg uses Speex again");
  linphone_conference_terminate(conference);
  linphone_conference_unref(conference);
  HangUpAll();
  DialAndWait(anna);
  CheckCancellers(1, 0, codec + ": a call after the conference uses Speex");
  HangUpAll();
  linphone_core_enable_echo_cancellation(host, FALSE);
  OfferOnly("");
}

void TestPartialMerge() {
  auto &anna = peers[0], &ben = peers[1], &cleo = peers[2];
  DialAndWait(anna);
  DialAndWait(cleo);
  DialAndWait(ben);
  linphone_call_terminate(ben.host_leg);
  Eventually([&] { return sdk::IsEndedCallState(State(ben)); });
  auto* conference = sdk::CreateLocalConference(host);
  Check(!sdk::MergeCalls(conference, {anna.host_leg, ben.host_leg}), "merging an ended call fails");
  Check(Members(conference).empty(), "the admitted call is taken out again");
  Pump(2500);
  // The SDK had already queued a resume for the admitted call, so it can end up
  // running instead of held.
  Check((State(anna) == LinphoneCallStatePaused || Running(anna)) && State(cleo) == LinphoneCallStatePaused,
        "admitted and unrelated calls stay connected");
  const auto state = linphone_conference_get_state(conference);
  Check(state == LinphoneConferenceStateTerminated || state == LinphoneConferenceStateDeleted,
        "the failed mixer is gone");
  linphone_conference_unref(conference);
  auto* retry = Merge({anna.host_leg, cleo.host_leg});
  Check(linphone_conference_is_in(retry), "merging again works");
  linphone_conference_terminate(retry);
  Check(Eventually([] { return linphone_core_get_calls_nb(host) == 0; }), "ending hangs up every member");
  linphone_conference_unref(retry);
}

void TestSameRemote() {
  auto& anna = peers[0];
  DialAndWait(anna);
  auto* first = linphone_call_ref(anna.host_leg);
  Dial(anna);
  Check(sdk::HasSameRemote(first, anna.host_leg) && !sdk::HasSameRemote(first, peers[1].host_leg),
        "two calls to one address are recognized");
  linphone_call_unref(first);
  HangUpAll();
}

}  // namespace

int main(int argc, char** argv) {
  if (argc != 2) Fail("usage: verify_local_conference <empty-work-directory>");
  work = argv[1];
  linphone_logging_service_set_log_level_mask(linphone_logging_service_get(),
                                              std::getenv("VERBOSE") ? 0x3c : 0);
  host = StartCore(kHostPort, "sip:host@127.0.0.1");
  sdk::UseStandaloneEchoCanceller(host);
  auto* callbacks = linphone_factory_create_core_cbs(linphone_factory_get());
  linphone_core_cbs_set_call_state_changed(callbacks, &OnPeerCall);
  for (auto& peer : peers) {
    const std::string tone = work + "/" + peer.name + "-plays.wav";
    peer.heard = work + "/" + peer.name + "-hears.wav";
    WriteTone(tone, peer.tone);
    peer.core = StartCore(peer.port, "sip:" + std::string(peer.name) + "@127.0.0.1");
    linphone_core_set_use_files(peer.core, TRUE);
    linphone_core_set_play_file(peer.core, tone.c_str());
    linphone_core_set_record_file(peer.core, peer.heard.c_str());
    linphone_core_add_callbacks(peer.core, callbacks);
  }
  iterate_cores = [] {
    linphone_core_iterate(host);
    for (auto& peer : peers) linphone_core_iterate(peer.core);
  };
  Check(sdk::CreateLocalConference(host) == nullptr, "no conference without an account");
  RegisterHost();
  TestLeaveAndRejoin();
  TestRecording();
  TestStatistics();
  TestCoreMicrophoneSwitch();
  auto* log = linphone_logging_service_get();
  if (std::getenv("VERBOSE") == nullptr) linphone_logging_service_set_log_level_mask(log, 0x3c);
  auto* log_callbacks = linphone_factory_create_logging_service_cbs(linphone_factory_get());
  linphone_logging_service_cbs_set_log_message_written(log_callbacks, &CountCancellers);
  linphone_logging_service_add_callbacks(log, log_callbacks);
  TestEchoCancellers("PCMU");
  TestEchoCancellers("PCMA");
  TestEchoCancellers("opus");
  if (std::getenv("VERBOSE") == nullptr) linphone_logging_service_set_log_level_mask(log, 0);
  linphone_logging_service_remove_callbacks(log, log_callbacks);
  linphone_logging_service_cbs_unref(log_callbacks);
  TestPartialMerge();
  TestSameRemote();
  for (auto& peer : peers) {
    if (peer.host_leg) linphone_call_unref(peer.host_leg);
    linphone_core_stop(peer.core);
    linphone_core_unref(peer.core);
  }
  linphone_core_stop(host);
  linphone_core_unref(host);
  linphone_core_cbs_unref(callbacks);
  std::puts("PASS: local conference leave, rejoin, membership, recording, statistics, echo cancellers and merge rollback with real SDK media.");
  return 0;
}
