// Drives the compiled Linux plugin through its method and event channels, with
// a stand-in for Flutter's messenger. The other phones are plain SDK Cores in
// this process. Run through verify_plugin.sh.
#include <bctoolbox/logging.h>
#include <dlfcn.h>
#include <flutter_linux/flutter_linux.h>
#include <ortp/rtpsession.h>

#include <glib/gstdio.h>

#include <ctime>
#include <map>
#include <memory>
#include <optional>
#include <tuple>

#include "../linux/managed_settings.h"
#include "linphone_sdk_flutter_linux/linphone_sdk_flutter_linux_plugin.h"
#include "loopback.h"

namespace {

using Value = std::shared_ptr<FlValue>;

size_t Count(const std::string& text, const std::string& part);

LinphoneCore* last_started = nullptr;
LinphoneCore* host = nullptr;  // The plugin's Core, to check what reached the SDK.
std::map<int, int> jitter_algorithms;  // Per local RTP port.

}  // namespace

// The next two replace the SDK's functions, in order to watch the calls.
extern "C" LinphoneStatus linphone_core_start(LinphoneCore* core) {
  static const auto next =
      reinterpret_cast<LinphoneStatus (*)(LinphoneCore*)>(dlsym(RTLD_NEXT, "linphone_core_start"));
  last_started = core;
  return next(core);
}

extern "C" void rtp_session_set_jitter_buffer_params(RtpSession* session, const JBParameters* params) {
  static const auto next = reinterpret_cast<void (*)(RtpSession*, const JBParameters*)>(
      dlsym(RTLD_NEXT, "rtp_session_set_jitter_buffer_params"));
  jitter_algorithms[rtp_session_get_local_port(session)] = params->buffer_algorithm;
  next(session, params);
}

// --- Flutter stand-ins -------------------------------------------------------

struct Channel {
  FlBinaryMessengerMessageHandler handler;
  gpointer data;
  GDestroyNotify destroy;
};
std::map<std::string, Channel> channels;
std::vector<Value> events;

G_DECLARE_FINAL_TYPE(TestResponse, test_response, TEST, RESPONSE, FlBinaryMessengerResponseHandle)
struct _TestResponse {
  FlBinaryMessengerResponseHandle parent;
};
G_DEFINE_TYPE(TestResponse, test_response, fl_binary_messenger_response_handle_get_type())
static void test_response_class_init(TestResponseClass*) {}
static void test_response_init(TestResponse*) {}

struct Reply {
  std::string error;
  Value value;
};

Reply Decode(GBytes* envelope) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodResponse) answer =
      FL_METHOD_CODEC_GET_CLASS(codec)->decode_response(FL_METHOD_CODEC(codec), envelope, nullptr);
  if (!answer) Fail("decode a channel message");
  if (FL_IS_METHOD_ERROR_RESPONSE(answer)) {
    return {fl_method_error_response_get_code(FL_METHOD_ERROR_RESPONSE(answer)), nullptr};
  }
  return {"", Value(fl_value_ref(fl_method_response_get_result(answer, nullptr)), fl_value_unref)};
}

std::optional<Reply> response;
std::function<void(const Value&)> on_event;  // Runs while the plugin sends the event.

G_DECLARE_FINAL_TYPE(TestMessenger, test_messenger, TEST, MESSENGER, GObject)
struct _TestMessenger {
  GObject parent;
};
static void messenger_interface(FlBinaryMessengerInterface* type) {
  type->set_message_handler_on_channel = [](FlBinaryMessenger*, const gchar* name,
                                            FlBinaryMessengerMessageHandler handler, gpointer data,
                                            GDestroyNotify destroy) {
    const Channel old = channels[name];
    channels[name] = {handler, data, destroy};
    if (old.destroy) old.destroy(old.data);
  };
  type->send_response = [](FlBinaryMessenger*, FlBinaryMessengerResponseHandle*, GBytes* bytes,
                           GError**) -> gboolean {
    response = Decode(bytes);
    return TRUE;
  };
  type->send_on_channel = [](FlBinaryMessenger*, const gchar*, GBytes* bytes, GCancellable*,
                             GAsyncReadyCallback, gpointer) {
    events.push_back(Decode(bytes).value);
    if (on_event) on_event(events.back());
  };
  type->resize_channel = [](FlBinaryMessenger*, const gchar*, int64_t) {};
  type->set_warns_on_channel_overflow = [](FlBinaryMessenger*, const gchar*, bool) {};
  type->shutdown = [](FlBinaryMessenger*) {};
}
G_DEFINE_TYPE_WITH_CODE(TestMessenger, test_messenger, G_TYPE_OBJECT,
                        G_IMPLEMENT_INTERFACE(fl_binary_messenger_get_type(), messenger_interface))
static void test_messenger_class_init(TestMessengerClass*) {}
static void test_messenger_init(TestMessenger*) {}

FlBinaryMessenger* messenger = nullptr;

G_DECLARE_FINAL_TYPE(TestRegistrar, test_registrar, TEST, REGISTRAR, GObject)
struct _TestRegistrar {
  GObject parent;
};
static void registrar_interface(FlPluginRegistrarInterface* type) {
  type->get_messenger = [](FlPluginRegistrar*) { return messenger; };
}
G_DEFINE_TYPE_WITH_CODE(TestRegistrar, test_registrar, G_TYPE_OBJECT,
                        G_IMPLEMENT_INTERFACE(fl_plugin_registrar_get_type(), registrar_interface))
static void test_registrar_class_init(TestRegistrarClass*) {}
static void test_registrar_init(TestRegistrar*) {}

namespace {

// --- Channel client ----------------------------------------------------------

Value Null() { return Value(fl_value_new_null(), fl_value_unref); }
Value Bool(bool value) { return Value(fl_value_new_bool(value), fl_value_unref); }
Value Int(int64_t value) { return Value(fl_value_new_int(value), fl_value_unref); }
Value Float(double value) { return Value(fl_value_new_float(value), fl_value_unref); }
Value String(const std::string& value) {
  return Value(fl_value_new_string(value.c_str()), fl_value_unref);
}
Value List(const std::vector<std::string>& items) {
  Value list(fl_value_new_list(), fl_value_unref);
  for (const auto& item : items) fl_value_append_take(list.get(), fl_value_new_string(item.c_str()));
  return list;
}
Value Map(const std::vector<std::pair<const char*, Value>>& entries) {
  Value map(fl_value_new_map(), fl_value_unref);
  for (const auto& [key, value] : entries) fl_value_set_string(map.get(), key, value.get());
  return map;
}

Reply Invoke(const char* channel, const char* method, const Value& args) {
  response.reset();
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(GBytes) bytes = FL_METHOD_CODEC_GET_CLASS(codec)->encode_method_call(
      FL_METHOD_CODEC(codec), method, args.get(), nullptr);
  g_autoptr(TestResponse) handle = TEST_RESPONSE(g_object_new(test_response_get_type(), nullptr));
  const auto& target = channels.at(channel);
  target.handler(messenger, channel, bytes, FL_BINARY_MESSENGER_RESPONSE_HANDLE(handle), target.data);
  if (!response) Fail(std::string(method) + " did not answer");
  return *response;
}

Reply Send(const char* method, const Value& args = Null()) {
  return Invoke("linphone_sdk_flutter/methods", method, args);
}

Value Call(const char* method, const Value& args = Null()) {
  auto reply = Send(method, args);
  if (!reply.error.empty()) Fail(std::string(method) + " failed with " + reply.error);
  return reply.value;
}

void CheckError(const char* method, const Value& args, const std::string& code, const std::string& what) {
  const auto reply = Send(method, args);
  if (reply.error != code) std::printf("    got '%s'\n", reply.error.c_str());
  Check(reply.error == code, what);
}

std::string Show(const Value& value) {
  g_autofree gchar* text = fl_value_to_string(value.get());
  return text;
}

// Looks a value up by its path, such as {"details", "remoteHeld"}.
Value Get(const Value& value, const std::vector<const char*>& path) {
  FlValue* current = value.get();
  for (const char* key : path) {
    if (!current || fl_value_get_type(current) != FL_VALUE_TYPE_MAP) return nullptr;
    current = fl_value_lookup_string(current, key);
  }
  return current ? Value(fl_value_ref(current), fl_value_unref) : nullptr;
}

std::string GetText(const Value& value, const std::vector<const char*>& path) {
  const auto found = Get(value, path);
  return found && fl_value_get_type(found.get()) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(found.get()) : "";
}

int64_t GetInt(const Value& value, const std::vector<const char*>& path) {
  const auto found = Get(value, path);
  return found && fl_value_get_type(found.get()) == FL_VALUE_TYPE_INT ? fl_value_get_int(found.get()) : -1;
}

// 1, 0, or -1 when the key is missing.
int GetBool(const Value& value, const std::vector<const char*>& path) {
  const auto found = Get(value, path);
  return found && fl_value_get_type(found.get()) == FL_VALUE_TYPE_BOOL ? fl_value_get_bool(found.get()) : -1;
}

Value FindEvent(const char* kind, const std::string& state, const std::string& call_id = "") {
  for (auto event = events.rbegin(); event != events.rend(); ++event) {
    if (GetText(*event, {"kind"}) == kind && GetText(*event, {"state"}) == state &&
        (call_id.empty() || GetText(*event, {"callId"}) == call_id)) {
      return *event;
    }
  }
  return nullptr;
}

Value WaitEvent(const char* kind, const std::string& state, const std::string& call_id = "") {
  if (!Eventually([&] { return FindEvent(kind, state, call_id) != nullptr; })) {
    for (const auto& event : events) std::printf("    %s\n", Show(event).c_str());
    Fail(std::string("event ") + kind + " " + state);
  }
  return FindEvent(kind, state, call_id);
}

Value Row(const std::string& call_id) {
  const auto calls = Call("getCalls");
  for (size_t i = 0; i < fl_value_get_length(calls.get()); ++i) {
    Value row(fl_value_ref(fl_value_get_list_value(calls.get(), i)), fl_value_unref);
    if (GetText(row, {"id"}) == call_id) return row;
  }
  return nullptr;
}

bool InState(const std::string& call_id, const char* state) {
  return GetText(Row(call_id), {"state"}) == state;
}

// --- Audio -------------------------------------------------------------------

std::string work;

// What the host plays on one virtual output since a point in time.
struct Output {
  std::string path;
  size_t from = 0;

  size_t Size() const {
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    return in ? static_cast<size_t>(in.tellg()) & ~size_t{1} : 0;
  }
  void Mark() { from = Size(); }
  std::vector<int16_t> Samples() const {
    std::vector<int16_t> samples((Size() - from) / 2);
    std::ifstream in(path, std::ios::binary);
    in.seekg(static_cast<std::streamoff>(from));
    in.read(reinterpret_cast<char*>(samples.data()), static_cast<std::streamsize>(samples.size() * 2));
    return samples;
  }
  // Milliseconds in which this tone is audible.
  int Duration(double frequency) const {
    const auto samples = Samples();
    int blocks = 0;
    for (size_t i = 0; i + 800 <= samples.size(); i += 800) {
      if (ToneLevel({samples.begin() + static_cast<long>(i), samples.begin() + static_cast<long>(i) + 800},
                    frequency, 16000) > 500) {
        ++blocks;
      }
    }
    return blocks * 50;
  }
};

Output speaker, bell;

void CheckPlayed(const Output& output, double frequency, int low, int high, const std::string& what) {
  const int duration = output.Duration(frequency);
  char detail[64];
  std::snprintf(detail, sizeof detail, " (%d ms)", duration);
  Check(duration >= low && duration <= high, what + detail);
}

struct Peer {
  const char* name;
  int port;
  double tone;
  LinphoneCore* core = nullptr;
  std::string heard = {};
  std::string id = {};  // The plugin's ID of its call to this peer.
};
std::vector<Peer> peers{{"anna", 25071, 500}, {"ben", 25072, 700}};

long long RecordedBytes(const Peer& peer) {
  std::ifstream in(peer.heard, std::ios::binary | std::ios::ate);
  return in ? static_cast<long long>(in.tellg()) : 0;
}

uint32_t Rate(const Peer& peer) {
  auto* call = linphone_core_get_current_call(peer.core);
  auto* codec = call ? linphone_call_params_get_used_audio_payload_type(linphone_call_get_current_params(call))
                     : nullptr;
  return codec ? static_cast<uint32_t>(linphone_payload_type_get_clock_rate(codec)) : 0;
}

// The level of new audio only: two seconds pass first.
double PeerLevel(const Peer& peer, double frequency) {
  const auto before = RecordedBytes(peer);
  if (!Eventually([&] { return Rate(peer) && RecordedBytes(peer) - before > 4LL * Rate(peer); })) {
    Fail("record new audio");
  }
  return Level(peer.heard, frequency, Rate(peer));
}

void CheckPeer(const Peer& peer, double frequency, bool audible, const std::string& what) {
  const double level = PeerLevel(peer, frequency);
  char detail[64];
  std::snprintf(detail, sizeof detail, " (level %.0f)", level);
  Check(audible ? level > 1000 : level < 100, what + detail);
}

void Dial(Peer& peer) {
  const auto uri = "sip:" + std::string(peer.name) + "@127.0.0.1:" + std::to_string(peer.port);
  peer.id = fl_value_get_string(Call("dialCall", Map({{"uri", String(uri)}})).get());
}

void DialAndWait(Peer& peer) {
  Dial(peer);
  if (!Eventually([&] { return InState(peer.id, "StreamsRunning"); })) Fail("connect " + std::string(peer.name));
  Pump(2000);  // The first seconds of new audio are not steady.
}

void HangUp(const std::string& id) {
  Call("hangUpCall", Map({{"callId", String(id)}}));
  WaitEvent("call", "Released", id);
}

bool accept_calls = true;
LinphoneReason peer_reason = LinphoneReasonNone;
int peer_sip_code = 0;

void OnCall(LinphoneCore*, LinphoneCall* call, LinphoneCallState state, const char*) {
  if (state == LinphoneCallStateIncomingReceived && accept_calls) linphone_call_accept(call);
  if (state == LinphoneCallStateError || state == LinphoneCallStateEnd) {
    peer_reason = linphone_call_get_reason(call);
    peer_sip_code = linphone_error_info_get_protocol_code(linphone_call_get_error_info(call));
  }
}

// A call from a peer to the plugin. Returns once the host answered 180.
LinphoneCall* CallHost(Peer& peer) {
  auto* address = linphone_factory_create_address(linphone_factory_get(), "sip:host@127.0.0.1:5060");
  auto* call = linphone_core_invite_address(peer.core, address);
  linphone_address_unref(address);
  if (!call) Fail("call the host");
  return linphone_call_ref(call);
}

std::string DeviceId(const std::string& part) {
  const auto rows = Call("getAudioDevices");
  for (size_t i = 0; i < fl_value_get_length(rows.get()); ++i) {
    Value row(fl_value_ref(fl_value_get_list_value(rows.get(), i)), fl_value_unref);
    if (GetText(row, {"name"}).find(part) != std::string::npos && GetBool(row, {"canPlay"}) == 1) {
      if (GetText(row, {"type"}).empty()) Fail("device type");
      return GetText(row, {"id"});
    }
  }
  std::printf("    %s\n", Show(rows).c_str());
  Fail("find output " + part);
}

std::string Codecs(bool only_enabled) {
  std::string text;
  const auto rows = Call("getAudioCodecs");
  for (size_t i = 0; i < fl_value_get_length(rows.get()); ++i) {
    Value row(fl_value_ref(fl_value_get_list_value(rows.get(), i)), fl_value_unref);
    if (only_enabled && GetBool(row, {"enabled"}) != 1) continue;
    const auto id = GetText(row, {"name"}) + "/" + std::to_string(GetInt(row, {"clockRateHz"})) + "/" +
                    std::to_string(GetInt(row, {"channels"}));
    if (id != GetText(row, {"id"})) Fail("codec ID " + id);
    text += (text.empty() ? "" : " ") + id;
  }
  return text;
}

// --- Tests -------------------------------------------------------------------

void TestBeforeStart() {
  Check(fl_value_get_type(Call("getConferenceAudioSummary").get()) == FL_VALUE_TYPE_NULL, "no summary yet");
  Check(!fl_value_get_bool(Call("isPlaybackActive").get()), "no playback yet");
  Call("stopPlayback");
  CheckError("refreshRegistration", Null(), "NOT_REGISTERED", "nothing to refresh");
  CheckError("setRingtone", Map({{"filePath", String("ring.wav")}}), "INVALID_RINGTONE", "relative ringtone");
  CheckError("setMicrophoneGain", Map({{"decibels", Float(NAN)}}), "INVALID_ARGUMENT", "gain must be finite");
  CheckError("setUserAgent", Map({{"name", String("a b")}, {"version", String("1")}}), "INVALID_ARGUMENT",
             "user agent without spaces");
  CheckError("getCallStatistics", Map({{"callId", String("nothing")}}), "NO_CALL", "statistics of an unknown call");
  Check(fl_value_get_length(Call("takeEndedCalls").get()) == 0, "no ended calls yet");
  Call("setRecordingDirectory", Map({{"directoryPath", String(work)}}));
  Call("setRecordingDirectory", Map({}));
  for (const auto& path : {std::string("files"), std::string(), work + "/missing", work + "/speaker.raw"}) {
    CheckError("setRecordingDirectory", Map({{"directoryPath", String(path)}}), "INVALID_RECORDING_PATH",
               "refuse the recording directory '" + path + "'");
  }
  CheckError("setIncomingCallTimeout", Map({{"seconds", Int(0)}}), "INVALID_ARGUMENT", "a zero timeout");
  CheckError("setIncomingCallTimeout", Map({{"seconds", Float(2)}}), "INVALID_ARGUMENT", "a fractional timeout");
  CheckError("setCallMicrophoneMuted", Map({{"callId", String("nothing")}, {"muted", Bool(true)}}), "NO_CALL",
             "mute an unknown call");
  Check(last_started == nullptr, "none of these starts the Core");
}

void TestSettings() {
  Call("setUserAgent", Map({{"name", String("LabPhone")}, {"version", String("1.0+2")}}));
  host = last_started;
  Check(host != nullptr && linphone_core_get_global_state(host) == LinphoneGlobalOn, "a setting starts the Core");
  Check(linphone_core_get_account_list(host) == nullptr, "it needs no account");
  Check(std::string(linphone_config_get_string(linphone_core_get_config(host), "rtp", "jitter_buffer_algorithm",
                                               "")) == "basic", "jitter buffer setting");

  std::printf("    codecs: %s\n", Codecs(false).c_str());
  const auto before = Codecs(false), enabled = Codecs(true);
  for (const auto& ids : std::vector<std::vector<std::string>>{
           {}, {"opus/48000/2", "nothing/1/1"}, {"PCMA/8000/1", "PCMA/8000/1"}}) {
    CheckError("setAudioCodecs", Map({{"codecIds", List(ids)}}), "INVALID_ARGUMENT", "refuse a bad codec list");
  }
  Check(Codecs(false) == before && Codecs(true) == enabled, "a refused list changes nothing");
  Call("setAudioCodecs", Map({{"codecIds", List({"PCMA/8000/1", "opus/48000/2"})}}));
  Check(Codecs(true) == "PCMA/8000/1 opus/48000/2" && Codecs(false).rfind("PCMA/8000/1 opus/48000/2 ", 0) == 0,
        "the chosen codecs come first and only they are enabled");

  Call("setNatPolicy", Map({{"stunServer", String("stun.example.test:3478")}, {"iceEnabled", Bool(true)}}));
  const auto policy = [] {
    const auto* nat = linphone_core_get_nat_policy(host);
    const char* server = linphone_nat_policy_get_stun_server(nat);
    return std::string(server ? server : "") + (linphone_nat_policy_stun_enabled(nat) ? " stun" : "") +
           (linphone_nat_policy_ice_enabled(nat) ? " ice" : "") + (linphone_nat_policy_turn_enabled(nat) ? " turn" : "") +
           (linphone_nat_policy_upnp_enabled(nat) ? " upnp" : "");
  };
  Check(policy() == "stun.example.test:3478 stun ice", "STUN and ICE");
  Call("setNatPolicy", Map({{"iceEnabled", Bool(false)}}));
  Check(policy().empty(), "a second policy replaces everything");

  const std::string first = work + "/first.wav", second = work + "/SECOND.WAV", bytes = work + "/8bit.wav";
  WriteTones(first, {{1100, 1500}});
  WriteTones(second, {{1200, 1500}});
  WriteTones(bytes, {{1100, 1500}}, 16000, 8);
  const auto ring = [] {
    const char* path = linphone_core_get_ring(host);
    return std::string(path ? path : "");
  };
  const auto dnd = [](bool on) { Call("setDoNotDisturb", Map({{"enabled", Bool(on)}})); };
  const std::string original = ring();
  Check(!original.empty(), "the SDK has its own ringtone");
  dnd(true);
  Check(ring().empty(), "do not disturb is silent");
  Call("setRingtone", Map({{"filePath", String(first)}}));
  Check(ring().empty(), "a new ringtone stays silent");
  dnd(false);
  Check(ring() == first, "and is used afterwards");
  Call("setRingtone", Map({{"filePath", String(second)}}));
  dnd(true);
  dnd(true);
  dnd(false);
  Check(ring() == second, "do not disturb brings the ringtone back");
  Call("setRingtone", Map({}));
  Check(ring() == original, "no path restores the SDK's ringtone");
  CheckError("setRingtone", Map({{"filePath", String(work + "/missing.wav")}}), "INVALID_RINGTONE", "missing ringtone");
  CheckError("setRingtone", Map({{"filePath", String(work)}}), "INVALID_RINGTONE", "directory as ringtone");
  CheckError("setRingtone", Map({{"filePath", String(bytes)}}), "INVALID_RINGTONE", "8-bit ringtone");
  Check(ring() == original, "a refused ringtone changes nothing");
  Call("setRingtone", Map({{"filePath", String(second)}}));

  CheckError("setRingerDevice", Map({{"deviceId", String("nothing")}}), "AUDIO_DEVICE_UNAVAILABLE", "unknown ringer");
  Call("setRingerDevice", Map({{"deviceId", String(DeviceId("bell"))}}));
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("speaker"))}}));
}

void WaitPlayback() {
  if (!Eventually([] { return !fl_value_get_bool(Call("isPlaybackActive").get()); })) Fail("playback ends");
  Pump(500);
}

void TestPlayback() {
  const std::string tones = work + "/tones.wav", odd = work + "/odd.wav";
  WriteTones(tones, {{600, 1000}, {1000, 1000}, {1400, 1000}});
  WriteTones(odd, {{600, 1000}, {1000, 1000}}, 11025);
  const auto play = [](const std::string& path, std::optional<int> start, std::optional<int> end) {
    auto args = Map({{"filePath", String(path)}});
    if (start) fl_value_set_string_take(args.get(), "startMs", fl_value_new_int(*start));
    if (end) fl_value_set_string_take(args.get(), "endMs", fl_value_new_int(*end));
    return args;
  };
  CheckError("startPlayback", play("tones.wav", {}, {}), "PLAYBACK_FILE_ERROR", "relative playback file");
  CheckError("startPlayback", play(work + "/missing.wav", {}, {}), "PLAYBACK_FILE_ERROR", "missing playback file");
  CheckError("startPlayback", play(tones, 500, 500), "INVALID_ARGUMENT", "empty range");
  CheckError("startPlayback", play(tones, -1, 500), "INVALID_ARGUMENT", "negative start");
  CheckError("startPlayback", play(tones, 3000, {}), "INVALID_ARGUMENT", "start behind the file");
  speaker.Mark();
  bell.Mark();
  Call("startPlayback", play(tones, {}, 90000));
  Check(fl_value_get_bool(Call("isPlaybackActive").get()), "playback is active");
  WaitPlayback();
  CheckPlayed(speaker, 600, 900, 1100, "whole file: first second");
  CheckPlayed(speaker, 1000, 900, 1100, "whole file: second second");
  CheckPlayed(speaker, 1400, 900, 1100, "whole file: last second");
  CheckPlayed(bell, 600, 0, 0, "nothing on the other output");
  speaker.Mark();
  Call("startPlayback", play(tones, 1000, 2000));
  WaitPlayback();
  CheckPlayed(speaker, 600, 0, 0, "range: nothing before it");
  CheckPlayed(speaker, 1000, 900, 1100, "range: the chosen second");
  CheckPlayed(speaker, 1400, 0, 100, "range: nothing after it");
  speaker.Mark();
  Call("startPlayback", play(odd, 1001, {}));
  WaitPlayback();
  CheckPlayed(speaker, 600, 0, 100, "odd sample rate: nothing before the start");
  CheckPlayed(speaker, 1000, 850, 1100, "odd sample rate: a clean tone");
  speaker.Mark();
  Call("startPlayback", play(tones, {}, {}));
  Pump(300);
  Call("startPlayback", play(tones, 2000, {}));
  WaitPlayback();
  CheckPlayed(speaker, 600, 100, 450, "a second start ends the first playback");
  CheckPlayed(speaker, 1400, 900, 1100, "and plays");
  Call("startPlayback", play(tones, {}, {}));
  CheckError("startPlayback", play(work + "/missing.wav", {}, {}), "PLAYBACK_FILE_ERROR", "bad second file");
  Check(fl_value_get_bool(Call("isPlaybackActive").get()), "keeps the running playback");
  Call("stopPlayback");
  Check(!fl_value_get_bool(Call("isPlaybackActive").get()), "stop");
}

void TestRegistration() {
  const auto account = Map({{"identity", String("sip:host@127.0.0.2")},
                            {"registrar", String("sip:127.0.0.2:" + std::to_string(kRegistrarPort))},
                            {"username", String("host")},
                            {"password", String("unused")},
                            {"transport", String("udp")}});
  registrar_reply = "SIP/2.0 403 Private phrase\r\nRetry-After: 30\r\n";
  Call("register", account);
  auto event = WaitEvent("registration", "Failed");
  std::printf("    %s\n", Show(event).c_str());
  Check(GetText(event, {"result", "message"}) == "Private phrase", "with the server's phrase as its message");
  Check(GetInt(event, {"result", "sipCode"}) == 403 && GetText(event, {"result", "reason"}) == "Forbidden",
        "the event tells why registration failed");
  Check(Count(Show(event), "phrase") == 1, "which appears nowhere else");
  Call("unregister");
  CheckError("refreshRegistration", Null(), "NOT_REGISTERED", "no account to refresh");
  registrar_reply = "SIP/2.0 200 OK\r\n";
  Call("register", account);
  WaitEvent("registration", "Ok");
  Check(last_started == host, "registering keeps the Core");
  Check(last_register.find("User-Agent: LabPhone/1.0+2") != std::string::npos, "REGISTER carries the user agent");
  Check(Codecs(true) == "PCMA/8000/1 opus/48000/2", "codecs survive register and unregister");
  const int count = register_count;
  Call("refreshRegistration");
  Check(Eventually([&] { return register_count > count; }), "refresh sends another REGISTER");
  Eventually([] { return FindEvent("registration", "Ok") != nullptr; });
  Pump(300);
}

void TestIncoming() {
  auto& anna = peers[0];
  const std::string tones = work + "/tones.wav";
  Call("startPlayback", Map({{"filePath", String(tones)}}));
  events.clear();
  Pump(300);
  speaker.Mark();
  bell.Mark();
  auto* call = CallHost(anna);
  WaitEvent("call", "IncomingReceived");
  Check(!fl_value_get_bool(Call("isPlaybackActive").get()), "an incoming call stops the playback");
  const auto id = GetText(FindEvent("call", "IncomingReceived"), {"callId"});
  Pump(1000);
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("bell"))}}));
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("speaker"))}}));
  Pump(1500);
  CheckPlayed(bell, 1200, 1000, 2600, "the chosen file rings on the chosen device");
  CheckPlayed(speaker, 1200, 0, 0, "choosing an audio device does not move it");
  CheckError("rejectCall", Map({{"callId", String(id)}, {"reason", String("later")}}), "INVALID_ARGUMENT",
             "unknown reject reason");
  Call("rejectCall", Map({{"callId", String(id)}, {"reason", String("busy")}}));
  auto event = WaitEvent("call", "End", id);
  std::printf("    %s\n", Show(event).c_str());
  Check(Eventually([] { return peer_reason == LinphoneReasonBusy; }), "busy reaches the caller");
  // The SDK logs a busy rejection as aborted, not as declined.
  Check(GetText(event, {"details", "outcome"}) == "Aborted", "the event names the outcome");
  std::printf("    %s\n", Show(WaitEvent("call", "Released", id)).c_str());
  linphone_call_unref(call);
  Pump(300);

  // Without a reason the call is declined.
  events.clear();
  peer_reason = LinphoneReasonNone;
  call = CallHost(anna);
  const auto declined = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
  Call("rejectCall", Map({{"callId", String(declined)}}));
  Check(GetText(WaitEvent("call", "End", declined), {"details", "outcome"}) == "Declined", "a declined call");
  Check(Eventually([] { return peer_reason == LinphoneReasonDeclined; }), "declined reaches the caller");
  WaitEvent("call", "Released", declined);
  linphone_call_unref(call);
  Pump(300);

  // With do not disturb, nothing changes for the app or its user.
  Call("startPlayback", Map({{"filePath", String(tones)}}));
  Call("setDoNotDisturb", Map({{"enabled", Bool(true)}}));
  events.clear();
  bell.Mark();
  peer_reason = LinphoneReasonNone;
  call = CallHost(anna);
  Check(Eventually([] { return peer_reason == LinphoneReasonBusy; }), "do not disturb declines");
  Pump(300);
  Check(events.empty(), "and hides the call");
  Check(fl_value_get_bool(Call("isPlaybackActive").get()), "and keeps the playback");
  CheckPlayed(bell, 1200, 0, 0, "and does not ring");
  Call("stopPlayback");
  Call("setDoNotDisturb", Map({{"enabled", Bool(false)}}));
  linphone_call_unref(call);

  // Change the output while it rings, then answer.
  events.clear();
  bell.Mark();
  call = CallHost(anna);
  const auto answered = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
  Pump(600);
  CheckPlayed(bell, 1200, 200, 700, "it rings again afterwards");
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("bell"))}}));
  Call("answerCall", Map({{"callId", String(answered)}}));
  WaitEvent("call", "StreamsRunning", answered);
  Check(GetText(Row(answered), {"details", "outputDeviceId"}) == DeviceId("bell"),
        "the answered call uses the device chosen while it rang");
  bell.Mark();
  Pump(1500);
  CheckPlayed(bell, anna.tone, 700, 1600, "and is heard there");
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("speaker"))}}));
  HangUp(answered);
  linphone_call_unref(call);
}

LinphoneCall* PeerCall(const Peer& peer) {
  const auto* calls = linphone_core_get_calls(peer.core);
  if (!calls) Fail("call of " + std::string(peer.name));
  return static_cast<LinphoneCall*>(calls->data);
}

void TestCall() {
  auto &anna = peers[0], &ben = peers[1];
  Call("startPlayback", Map({{"filePath", String(work + "/tones.wav")}}));
  jitter_algorithms.clear();
  Dial(anna);
  Check(!fl_value_get_bool(Call("isPlaybackActive").get()), "an outgoing call stops the playback");
  if (!Eventually([&] { return InState(anna.id, "StreamsRunning"); })) Fail("connect anna");
  CheckError("startPlayback", Map({{"filePath", String(work + "/tones.wav")}}), "CALL_ACTIVE", "no playback in a call");
  bool basic = false;
  for (const auto& [port, algorithm] : jitter_algorithms) {
    // Unbound sessions have port -1. The peers' ports are those of StartCore.
    const bool peer_port = std::any_of(peers.begin(), peers.end(), [port = port](const Peer& peer) {
      const int first = 20000 + (peer.port - kHostPort) * 200;
      return port >= first && port < first + 200;
    });
    if (port > 0 && !peer_port) {
      Check(algorithm == OrtpJitterBufferBasic, "the host's stream uses the basic jitter buffer");
      basic = true;
    }
  }
  Check(basic, "saw the host's stream");
  auto row = Row(anna.id);
  std::printf("    %s\n", Show(row).c_str());
  Check(GetBool(row, {"details", "remoteHeld"}) == 0, "not held by the peer");
  Check(GetText(row, {"details", "outputDeviceId"}) == DeviceId("speaker") &&
            !GetText(row, {"details", "inputDeviceId"}).empty(), "device IDs");
  Check(!Get(row, {"details", "transferState"}) && !Get(row, {"details", "outcome"}), "unknown details are left out");
  Check(Eventually([&] {
          return Get(Call("getCallStatistics", Map({{"callId", String(anna.id)}})), {"roundTripMs"}) != nullptr;
        }), "statistics outside a conference");
  const auto statistics = Call("getCallStatistics", Map({{"callId", String(anna.id)}}));
  std::printf("    %s\n", Show(statistics).c_str());
  Check(GetText(statistics, {"codec"}) == "PCMA" && GetText(statistics, {"callId"}) == anna.id,
        "the first chosen codec is used");

  const double normal = PeerLevel(anna, kHostTone);
  // The SDK reads decibels as a power ratio: -6 dB is a quarter of the amplitude.
  Call("setMicrophoneGain", Map({{"decibels", Float(-6)}}));
  Pump(300);
  const double quiet = PeerLevel(anna, kHostTone);
  std::printf("    level %.0f, with -6 dB %.0f\n", normal, quiet);
  Check(quiet > normal * 0.15 && quiet < normal * 0.4, "the gain changes a running call");
  Call("mute", Map({{"muted", Bool(true)}}));
  Call("setMicrophoneGain", Map({{"decibels", Float(-6)}}));
  CheckPeer(anna, kHostTone, false, "a new gain keeps a muted call muted");
  Call("mute", Map({{"muted", Bool(false)}}));
  CheckPeer(anna, kHostTone, true, "and unmuting restores it");

  events.clear();
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("bell"))}}));
  Pump(100);
  Check(events.size() == 1 && GetText(events[0], {"details", "outputDeviceId"}) == DeviceId("bell"),
        "one event for a device change");
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("speaker"))}}));
  Pump(100);

  linphone_call_pause(PeerCall(anna));
  Check(Eventually([&] { return InState(anna.id, "PausedByRemote"); }) &&
            GetBool(Row(anna.id), {"details", "remoteHeld"}) == 1, "held by the peer");
  linphone_call_resume(PeerCall(anna));
  Check(Eventually([&] { return InState(anna.id, "StreamsRunning"); }) &&
            GetBool(Row(anna.id), {"details", "remoteHeld"}) == 0, "resumed by the peer");
  Pump(300);
  events.clear();
  Call("holdCall", Map({{"callId", String(anna.id)}}));
  WaitEvent("call", "Paused", anna.id);
  for (const auto& event : events) {
    if (GetBool(event, {"details", "remoteHeld"}) == 1) Fail("a local hold was reported as a remote hold");
  }
  Check(GetBool(Row(anna.id), {"details", "remoteHeld"}) != 1, "a local hold is not a remote hold");

  // The quiet gain also applies to the next call.
  DialAndWait(ben);
  const double next = PeerLevel(ben, kHostTone);
  std::printf("    next call: level %.0f\n", next);
  Check(next > normal * 0.15 && next < normal * 0.4, "the gain stays for the next call");
  Call("setMicrophoneGain", Map({{"decibels", Float(0)}}));

  events.clear();
  const auto uri = "sip:ben@127.0.0.1:" + std::to_string(ben.port);
  Call("transferCall", Map({{"callId", String(anna.id)}, {"uri", String(uri)}}));
  Check(Eventually([&] { return Get(FindEvent("call", "Paused", anna.id), {"details", "transferState"}) != nullptr; }),
        "a transfer sends call events");
  Pump(1500);
  std::string states;
  for (const auto& event : events) {
    if (GetText(event, {"callId"}) == anna.id) {
      states += " " + GetText(event, {"state"}) + ":" + GetText(event, {"details", "transferState"});
    }
  }
  std::printf("    transfer:%s\n", states.c_str());
  Check(states.find(":Connected") != std::string::npos, "until the transfer is connected");
  for (auto* peer : {&anna, &ben}) linphone_core_terminate_all_calls(peer->core);
  if (!Eventually([] { return fl_value_get_length(Call("getCalls").get()) == 0; })) Fail("end the calls");
  Pump(300);

  accept_calls = false;
  events.clear();
  Dial(anna);
  WaitEvent("call", "OutgoingRinging", anna.id);
  Check(GetBool(Row(anna.id), {"details", "remoteHeld"}) == -1, "no hold state before media");
  linphone_call_decline(PeerCall(anna), LinphoneReasonBusy);
  const auto ended = WaitEvent("call", "Error", anna.id);
  std::printf("    %s\n", Show(ended).c_str());
  Check(GetInt(ended, {"details", "result", "sipCode"}) == 486 && GetText(ended, {"details", "result", "reason"}) == "Busy",
        "the event tells why the call failed");
  WaitEvent("call", "Released", anna.id);
  accept_calls = true;
}

std::string Merge() {
  auto &anna = peers[0], &ben = peers[1];
  const auto id = Call("createConference", Map({{"callIds", List({anna.id, ben.id})}}));
  if (!Eventually([&] { return InState(anna.id, "StreamsRunning") && InState(ben.id, "StreamsRunning"); })) {
    Fail("conference legs running");
  }
  Pump(2000);
  return fl_value_get_string(id.get());
}

void LogFault(const char* domain, BctbxLogLevel level, const char* format, ...) {
  va_list args;
  va_start(args, format);
  bctbx_logv(domain, level, format, args);
  va_end(args);
}

void TestConference() {
  auto &anna = peers[0], &ben = peers[1];
  const auto mute = [](const std::string& id, bool muted) {
    return Map({{"conferenceId", String(id)}, {"muted", Bool(muted)}});
  };
  const auto summary = [] { return Call("getConferenceAudioSummary"); };
  CheckError("setConferenceMicrophoneMuted", mute("nothing", true), "NO_CONFERENCE", "no conference to mute");
  DialAndWait(anna);
  DialAndWait(ben);
  const auto id = Merge();
  Check(GetBool(Call("getConference"), {"microphoneMuted"}) == 0, "a conference starts unmuted");
  CheckPeer(anna, kHostTone, true, "anna hears the host");
  events.clear();
  Call("setConferenceMicrophoneMuted", mute(id, true));
  Check(GetBool(FindEvent("conference", "Created"), {"conference", "microphoneMuted"}) == 1, "muting sends an event");
  Check(GetBool(Call("getConference"), {"microphoneMuted"}) == 1, "the snapshot says muted");
  CheckPeer(anna, kHostTone, false, "anna does not hear the muted host");
  CheckPeer(ben, kHostTone, false, "ben does not hear the muted host");
  CheckPeer(anna, ben.tone, true, "anna still hears ben");
  CheckPeer(ben, anna.tone, true, "ben still hears anna");
  const auto leave = Map({{"conferenceId", String(id)}});
  Call("leaveConference", leave);
  Check(GetBool(Call("getConference"), {"microphoneMuted"}) == 1, "still muted while away");
  Call("rejoinConference", leave);
  Check(GetBool(Call("getConference"), {"microphoneMuted"}) == 1, "still muted after rejoining");
  CheckPeer(anna, kHostTone, false, "anna still does not hear the host");
  Call("setConferenceMicrophoneMuted", mute(id, false));
  CheckPeer(anna, kHostTone, true, "anna hears the unmuted host");
  Call("setConferenceMicrophoneMuted", mute(id, true));
  Call("setMicrophoneGain", Map({{"decibels", Float(0)}}));
  CheckPeer(anna, kHostTone, false, "a new gain keeps the conference muted");
  Call("setConferenceMicrophoneMuted", mute(id, false));
  CheckPeer(anna, kHostTone, true, "anna hears the host");
  const double mixed = PeerLevel(anna, kHostTone), other = PeerLevel(anna, ben.tone);
  Call("setMicrophoneGain", Map({{"decibels", Float(-6)}}));
  Pump(2500);  // The mixer reopens the microphone, and a new capture is silent for about two seconds.
  const double gained = PeerLevel(anna, kHostTone), unchanged = PeerLevel(anna, ben.tone);
  std::printf("    host %.0f, with -6 dB %.0f; ben %.0f, then %.0f\n", mixed, gained, other, unchanged);
  Check(gained > mixed * 0.15 && gained < mixed * 0.4, "the gain changes what a running conference hears");
  Check(unchanged > other * 0.7 && unchanged < other * 1.4, "and leaves the other participants alone");
  Check(GetBool(Call("getConference"), {"joined"}) == 1, "the host stays joined");
  Call("setConferenceMicrophoneMuted", mute(id, true));
  Call("setMicrophoneGain", Map({{"decibels", Float(0)}}));
  CheckPeer(anna, kHostTone, false, "a gain change keeps the muted mix muted");

  Check(Eventually([&] { return Get(summary(), {"worstRoundTripMs"}) != nullptr; }), "the summary has measurements");
  // Real faults are hard to cause here, so log the SDK's own lines, as its
  // media threads do.
  const auto faults = summary();
  std::thread([] {
    LogFault("mediastreamer", BCTBX_LOG_WARNING, "Too much data in channel %i, %i ms in excess dropped", 7, 40);
    LogFault("ortp", BCTBX_LOG_ERROR, "Jitter buffer stays unconverged for one second, reset it.");
    LogFault("mediastreamer", BCTBX_LOG_WARNING, "%s: We are late of %d miliseconds.", "Mixer", 9000);
  }).join();
  auto running = summary();
  std::printf("    %s\n", Show(running).c_str());
  Check(GetInt(running, {"mixerCuts"}) == GetInt(faults, {"mixerCuts"}) + 1 &&
            GetInt(running, {"mixerCutMs"}) == GetInt(faults, {"mixerCutMs"}) + 40 &&
            GetInt(running, {"jitterBufferResets"}) == 1 && GetInt(running, {"worstTickerDelayMs"}) == 9000,
        "faults are counted");
  Check(GetText(running, {"conferenceId"}) == id && GetInt(running, {"legCount"}) == 2, "ID and number of calls");
  const auto statistics = Call("getCallStatistics", Map({{"callId", String(anna.id)}}));
  Check(GetText(statistics, {"callId"}) == anna.id && GetInt(statistics, {"packetsReceived"}) > 0,
        "call statistics inside a conference");

  // The muted conference must not mute anything else.
  Call("removeConferenceCall", Map({{"conferenceId", String(id)}, {"callId", String(ben.id)}}));
  Check(Eventually([&] { return InState(ben.id, "Paused"); }), "remove ben");
  Call("resumeCall", Map({{"callId", String(ben.id)}}));
  Check(Eventually([&] { return InState(ben.id, "StreamsRunning"); }), "talk to ben alone");
  Pump(2000);
  CheckPeer(ben, kHostTone, true, "ben hears the host outside the conference");
  Call("addConferenceCall", Map({{"conferenceId", String(id)}, {"callId", String(ben.id)}}));
  Check(Eventually([&] { return GetBool(Call("getConference"), {"joined"}) == 1; }), "back in the conference");
  Pump(2000);
  CheckPeer(ben, kHostTone, false, "which is still muted");
  Call("endConference", leave);
  // The mixer can be gone before the plugin reads it again.
  Check(Eventually([] { return FindEvent("conference", "Terminated") || FindEvent("conference", "Deleted"); }),
        "the conference ends");
  if (!Eventually([] { return fl_value_get_length(Call("getCalls").get()) == 0; })) Fail("end the conference");
  const auto ended = summary();
  Pump(1200);
  LogFault("ortp", BCTBX_LOG_ERROR, "Jitter buffer stays unconverged for one second, reset it.");
  Check(GetText(ended, {"conferenceId"}) == id && Show(summary()) == Show(ended), "the summary is frozen at the end");
  Check(GetInt(ended, {"legCount"}) == 2, "a call that came back counts once");

  DialAndWait(anna);
  CheckPeer(anna, kHostTone, true, "a later call is not muted");
  DialAndWait(ben);
  // A merge that fails half-way: the second call ends without the plugin
  // hearing about it before it asks the SDK.
  linphone_core_set_max_calls(host, 8);
  const auto next = Merge();
  Check(GetBool(Call("getConference"), {"microphoneMuted"}) == 0, "a new conference is not muted");
  CheckPeer(ben, kHostTone, true, "ben hears the host there");
  Check(GetText(summary(), {"conferenceId"}) == next && GetInt(summary(), {"jitterBufferResets"}) == 0,
        "a new conference has its own summary");
  // With a level that hides the lines there is nothing to count.
  linphone_logging_service_set_log_level_mask(linphone_logging_service_get(), LinphoneLogLevelFatal);
  Check(!Get(summary(), {"mixerCuts"}) && !Get(summary(), {"worstTickerDelayMs"}), "hidden faults are left out");
  linphone_logging_service_set_log_level_mask(
      linphone_logging_service_get(), LinphoneLogLevelWarning | LinphoneLogLevelError | LinphoneLogLevelFatal);
}

// --- Several accounts --------------------------------------------------------

std::string Md5(const std::string& text) {
  g_autofree char* digest = g_compute_checksum_for_string(G_CHECKSUM_MD5, text.c_str(), -1);
  return digest;
}

// The value of a parameter of the Authorization header, without quotes.
std::string AuthParam(const std::string& header, const std::string& name) {
  for (size_t at = header.find(name + "="); at != std::string::npos; at = header.find(name + "=", at + 1)) {
    if (at == 0 || (header[at - 1] != ' ' && header[at - 1] != ',')) continue;
    size_t from = at + name.size() + 1;
    if (header[from] == '"') return header.substr(from + 1, header.find('"', from + 1) - from - 1);
    return header.substr(from, header.find_first_of(",\r", from) - from);
  }
  return "";
}

// A registrar that challenges every REGISTER and checks the digest. Both use the
// same realm, so that only the domain tells their credentials apart.
struct DigestRegistrar {
  int fd = -1;
  std::map<std::string, std::string> passwords;  // By digest login.
  std::map<std::string, int> accepted, refused;
  int removed = 0;  // Accepted requests to remove a binding.
  // While set, the answer to an accepted REGISTER waits for Release.
  bool hold = false;
  std::string held;
  sockaddr_in held_from{};
  // Calls through this registrar go on to the peers, and their answers back.
  int invites = 0;
  sockaddr_in caller{};

  void Open(uint32_t address_offset) {
    fd = socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_port = htons(25090);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK + address_offset);
    if (fd < 0 || bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof address) != 0) {
      Fail("open a digest registrar");
    }
  }

  void Serve() {
    if (fd < 0) return;
    char buffer[8192];
    sockaddr_in from{};
    socklen_t length = sizeof from;
    const auto count = recvfrom(fd, buffer, sizeof buffer, 0, reinterpret_cast<sockaddr*>(&from), &length);
    if (count <= 0) return;
    std::istringstream request(std::string(buffer, static_cast<size_t>(count)));
    std::string line, copied, authorization, expires = "3600";
    if (!std::getline(request, line)) return;
    if (line.rfind("REGISTER ", 0) != 0) {
      Forward(buffer, static_cast<size_t>(count), line, from);
      return;
    }
    while (std::getline(request, line) && line != "\r") {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      if (line.rfind("Authorization:", 0) == 0) authorization = line;
      if (line.rfind("Expires:", 0) == 0) expires = std::to_string(std::atoi(line.c_str() + 8));
      for (const char* name : {"Via:", "From:", "To:", "Call-ID:", "CSeq:", "Contact:"}) {
        if (line.rfind(name, 0) != 0) continue;
        copied += line + (std::strcmp(name, "To:") == 0 ? ";tag=digest\r\n" : "\r\n");
      }
    }
    const auto user = AuthParam(authorization, "username");
    const auto known = passwords.find(user);
    const bool valid =
        known != passwords.end() &&
        AuthParam(authorization, "response") ==
            Md5(Md5(user + ":example.test:" + known->second) + ":fixed:" +
                Md5("REGISTER:" + AuthParam(authorization, "uri")));
    std::string reply;
    if (valid) {
      ++accepted[user];
      if (expires == "0") ++removed;
      reply = "SIP/2.0 200 OK\r\n" + copied + "Expires: " + expires + "\r\n";
    } else {
      if (!authorization.empty()) ++refused[user];
      reply = "SIP/2.0 401 Unauthorized\r\n" + copied +
              "WWW-Authenticate: Digest realm=\"example.test\", nonce=\"fixed\", algorithm=MD5\r\n";
    }
    reply += "Content-Length: 0\r\n\r\n";
    if (valid && hold) {
      held = reply;
      held_from = from;
      return;
    }
    sendto(fd, reply.data(), reply.size(), 0, reinterpret_cast<sockaddr*>(&from), length);
  }

  // A stateless proxy for calls to peers at 127.0.0.1. It adds its own Via, so
  // that the host does not learn the proxy's address as its own.
  void Forward(const char* data, size_t size, const std::string& first, const sockaddr_in& from) {
    std::string message(data, size);
    sockaddr_in to = caller;
    if (first.rfind("SIP/2.0", 0) == 0) {
      const auto via = message.find("\r\nVia:");
      if (via == std::string::npos) return;
      message.erase(via, message.find("\r\n", via + 2) - via);
    } else {
      const auto at = first.find("@127.0.0.1:");
      if (at == std::string::npos) return;
      if (first.rfind("INVITE ", 0) == 0) ++invites;
      caller = from;
      to = from;
      to.sin_port = htons(static_cast<uint16_t>(std::atoi(first.c_str() + at + 11)));
      // The same branch for the same transaction, as CANCEL and ACK need it.
      const auto branch = message.find("branch=z9hG4bK");
      if (branch == std::string::npos) return;
      char own[64] = {};
      socklen_t length = sizeof(sockaddr_in);
      sockaddr_in here{};
      getsockname(fd, reinterpret_cast<sockaddr*>(&here), &length);
      inet_ntop(AF_INET, &here.sin_addr, own, sizeof own);
      message.insert(message.find("\r\n") + 2,
                     "Via: SIP/2.0/UDP " + std::string(own) + ":25090;branch=" +
                         message.substr(branch + 7, message.find_first_of(";,\r", branch) - branch - 7) +
                         ".proxy\r\n");
    }
    sendto(fd, message.data(), message.size(), 0, reinterpret_cast<sockaddr*>(&to), sizeof to);
  }

  void Release() {
    hold = false;
    sendto(fd, held.data(), held.size(), 0, reinterpret_cast<sockaddr*>(&held_from), sizeof held_from);
    held.clear();
  }
};

DigestRegistrar registrars[2];

Value Account(const std::string& user, int server, const std::string& login, const std::string& password) {
  const std::string domain = "127.0.0." + std::to_string(2 + server);
  return Map({{"identity", String("sip:" + user + "@" + domain)},
              {"registrar", String("sip:" + domain + ":25090")},
              {"username", String(login)},
              {"password", String(password)},
              {"transport", String("udp")}});
}

std::string Add(const Value& account) { return fl_value_get_string(Call("addAccount", account).get()); }

Value AccountArg(const std::string& id) { return Map({{"accountId", String(id)}}); }

std::vector<Value> Accounts() {
  const auto list = Call("getAccounts");
  std::vector<Value> result;
  for (size_t i = 0; i < fl_value_get_length(list.get()); ++i) {
    result.emplace_back(fl_value_ref(fl_value_get_list_value(list.get(), i)), fl_value_unref);
  }
  return result;
}

int Registrations(const std::string& id, const std::string& state) {
  return static_cast<int>(std::count_if(events.begin(), events.end(), [&](const Value& event) {
    return GetText(event, {"kind"}) == "registration" && GetText(event, {"accountId"}) == id &&
           GetText(event, {"state"}) == state;
  }));
}

void WaitRegistration(const std::string& id, const char* state, const std::string& what) {
  const bool seen = Eventually([&] { return Registrations(id, state) > 0; });
  if (!seen) {
    for (const auto& event : events) std::printf("    %s\n", Show(event).c_str());
  }
  Check(seen, what);
}

int Credentials() {
  return static_cast<int>(bctbx_list_size(linphone_core_get_auth_info_list(host)));
}

// A refresh shows as Refreshing until the registrar has answered.
void WaitAllOk() {
  if (!Eventually([] {
        const auto rows = Accounts();
        return std::all_of(rows.begin(), rows.end(), [](const Value& row) { return GetText(row, {"state"}) == "Ok"; });
      })) {
    Fail("accounts registered again");
  }
}

std::string CallFrom(Peer& peer, const std::string& account) {
  WaitAllOk();
  const auto uri = "sip:" + std::string(peer.name) + "@127.0.0.1:" + std::to_string(peer.port);
  peer.id = fl_value_get_string(
      Call("dialCall", Map({{"uri", String(uri)}, {"accountId", String(account)}})).get());
  if (!Eventually([&] { return InState(peer.id, "StreamsRunning"); })) Fail("connect " + std::string(peer.name));
  return peer.id;
}

// The user and host that the peer sees as the caller.
std::string CallerSeenBy(const Peer& peer) {
  const auto* from = linphone_call_get_remote_address(PeerCall(peer));
  return std::string(linphone_address_get_username(from)) + "@" + linphone_address_get_domain(from);
}

bool OneRunningCall() {
  const auto calls = Call("getCalls");
  return fl_value_get_length(calls.get()) == 1 &&
         Show(calls).find("state: StreamsRunning") != std::string::npos;
}

void EndAllCalls() {
  for (auto& peer : peers) linphone_core_terminate_all_calls(peer.core);
  if (!Eventually([] { return fl_value_get_length(Call("getCalls").get()) == 0; })) Fail("end the calls");
  Pump(500);
}

// An account that leaves while the registrar has not answered yet still removes
// its binding once the answer is there.
void TestLeaveInFlight() {
  auto& server = registrars[0];
  for (const bool refreshing : {false, true}) {
    const std::string when = refreshing ? " during a refresh" : " during the first REGISTER";
    events.clear();
    server.hold = !refreshing;
    const auto id = Add(Account("alice", 0, "alice", "first-secret"));
    if (refreshing) {
      WaitRegistration(id, "Ok", "registered before the refresh");
      server.hold = true;
      Call("refreshRegistration", AccountArg(id));
    }
    Check(Eventually([&] { return !server.held.empty(); }), "the answer is outstanding" + when);
    const int removed = server.removed;
    events.clear();
    Call("removeAccount", AccountArg(id));
    Pump(300);
    server.Release();
    WaitRegistration(id, "Cleared", "a removal" + when + " ends with Cleared");
    Check(server.removed > removed, "and removes the binding");
    Check(Eventually([] { return Accounts().empty(); }) && Credentials() == 0, "and the account");
  }
}

// An account that is being removed, and the last event of each removal.
void TestRemoving() {
  auto& server = registrars[0];
  auto& anna = peers[0];
  const auto anna_uri = "sip:anna@127.0.0.1:" + std::to_string(anna.port);
  const auto leaving = Add(Account("alice", 0, "alice", "first-secret"));
  const auto staying = Add(Account("alice", 1, "alice", "second-secret"));
  WaitRegistration(leaving, "Ok", "the account to remove is registered");
  WaitRegistration(staying, "Ok", "and the one that stays");
  server.hold = true;  // The removal gets no answer.
  events.clear();
  Call("removeAccount", AccountArg(leaving));
  Check(Eventually([&] { return !server.held.empty(); }), "the unregister answer is outstanding");
  Call("removeAccount", AccountArg(leaving));
  auto rows = Accounts();
  Check(rows.size() == 2 && GetText(rows[0], {"id"}) == leaving, "a removing account stays listed");
  events.clear();
  Invoke("linphone_sdk_flutter/events", "cancel", Null());
  Invoke("linphone_sdk_flutter/events", "listen", Null());
  Pump(300);
  Check(std::count_if(events.begin(), events.end(), [&](const Value& event) {
          return GetText(event, {"accountId"}) == leaving;
        }) == 1, "and in the replay");
  CheckError("dialCall", Map({{"uri", String(anna_uri)}, {"accountId", String(leaving)}}), "NOT_REGISTERED",
             "no call from a removing account");
  Call("dial", Map({{"uri", String(anna_uri)}}));
  Check(Eventually([] { return OneRunningCall(); }) &&
            Eventually([&] { return linphone_core_get_calls(anna.core) && CallerSeenBy(anna) == "alice@127.0.0.3"; }),
        "it is not a choice without an accountId");
  EndAllCalls();
  Check(Eventually([] { return Accounts().size() == 1; }), "removed without an answer");
  Check(Registrations(leaving, "Failed") == 1, "with a last event Failed");
  server.hold = false;
  server.held.clear();

  events.clear();
  const auto wrong = Add(Account("alice", 0, "alice", "wrong-secret"));
  WaitRegistration(wrong, "Failed", "a wrong password fails");
  events.clear();
  Call("removeAccount", AccountArg(wrong));
  Pump(300);
  Check(Registrations(wrong, "None") == 1 && events.size() == 1, "a failed account ends with None");
  events.clear();
  Call("removeAccount", AccountArg(staying));
  WaitRegistration(staying, "Cleared", "an answered removal ends with Cleared");
  Check(Eventually([] { return Accounts().empty(); }) && Registrations(staying, "Cleared") == 1,
        "which comes once");
}

void TestAccounts() {
  auto &anna = peers[0], &ben = peers[1];
  Call("shutdown");
  Check(Accounts().empty(), "no accounts after shutdown");
  Call("setUserAgent", Map({{"name", String("LabPhone")}, {"version", String("1")}}));
  host = last_started;
  linphone_core_enable_ipv6(host, FALSE);
  linphone_core_enable_echo_cancellation(host, FALSE);
  registrars[0].Open(1);
  registrars[1].Open(2);
  registrars[0].passwords = {{"alice", "first-secret"}, {"bob-login", "third-secret"}};
  registrars[1].passwords = {{"alice", "second-secret"}};

  for (const char* method : {"startForegroundService", "stopForegroundService", "isForegroundServiceRunning",
                             "requestNotificationPermission", "canUseFullScreenIntent",
                             "openFullScreenIntentSettings"}) {
    CheckError(method, Null(), "UNSUPPORTED", std::string(method) + " is Android only");
  }
  Check(Show(Call("getManagedCapabilities")).find("multipleAccounts") != std::string::npos, "capability");
  CheckError("dialCall", Map({{"uri", String("sip:anna@127.0.0.1")}}), "NOT_REGISTERED", "no account to call from");

  events.clear();
  const auto first = Add(Account("alice", 0, "alice", "first-secret"));
  CheckError("addAccount", Account("alice", 0, "alice", "other"), "ACCOUNT_EXISTS", "the same identity twice");
  CheckError("register", Account("alice", 0, "alice", "other"), "ACCOUNT_EXISTS", "nor by register");
  CheckError("addAccount", Map({{"identity", String("sip:carol@127.0.0.2")}}), "INVALID_ARGUMENT", "missing fields");
  Check(Credentials() == 1 && Accounts().size() == 1, "a refused account leaves nothing behind");
  const auto second = Add(Account("alice", 1, "alice", "second-secret"));
  const auto third = Add(Account("bob", 0, "bob-login", "third-secret"));
  Check(first != second && second != third, "distinct IDs");
  WaitRegistration(first, "Ok", "same user on the first registrar, with its password");
  WaitRegistration(second, "Ok", "same user on the second registrar, with its password");
  WaitRegistration(third, "Ok", "another user with its own login on the first registrar");
  Check(registrars[0].refused.empty() && registrars[1].refused.empty(), "no wrong password was sent");

  auto accounts = Accounts();
  Check(accounts.size() == 3 && GetText(accounts[0], {"id"}) == first && GetText(accounts[1], {"id"}) == second &&
            GetText(accounts[2], {"id"}) == third,
        "accounts in the order added");
  Check(GetText(accounts[1], {"identity"}) == "sip:alice@127.0.0.3" && GetText(accounts[1], {"state"}) == "Ok",
        "identity and state");
  Check(Show(Call("getAccounts")).find("secret") == std::string::npos &&
            Show(Call("getAccounts")).find("bob-login") == std::string::npos,
        "without password or login");

  events.clear();
  Invoke("linphone_sdk_flutter/events", "cancel", Null());
  Invoke("linphone_sdk_flutter/events", "listen", Null());
  Pump(300);
  Check(Registrations(first, "Ok") == 1 && Registrations(second, "Ok") == 1 && Registrations(third, "Ok") == 1,
        "a new listener gets one registration event per account");

  const auto anna_uri = "sip:anna@127.0.0.1:" + std::to_string(anna.port);
  CheckError("dialCall", Map({{"uri", String(anna_uri)}}), "ACCOUNT_REQUIRED", "no silent choice");
  CheckError("dial", Map({{"uri", String(anna_uri)}}), "ACCOUNT_REQUIRED", "nor by dial");
  CheckError("dialCall", Map({{"uri", String(anna_uri)}, {"accountId", String("nothing")}}), "NOT_FOUND",
             "unknown account to call from");
  CheckError("removeAccount", AccountArg("nothing"), "NOT_FOUND", "unknown account to remove");
  CheckError("refreshRegistration", AccountArg("nothing"), "NOT_FOUND", "unknown account to refresh");
  const auto count = [](int server, const char* user) { return registrars[server].accepted[user]; };
  int alice0 = count(0, "alice"), alice1 = count(1, "alice"), bob = count(0, "bob-login");
  Call("refreshRegistration", AccountArg(second));
  Check(Eventually([&] { return count(1, "alice") > alice1; }), "refresh one account");
  Check(count(0, "alice") == alice0 && count(0, "bob-login") == bob, "and only that one");
  alice1 = count(1, "alice");
  Call("refreshRegistration");
  Check(Eventually([&] { return count(0, "alice") > alice0 && count(1, "alice") > alice1 && count(0, "bob-login") > bob; }),
        "refresh all accounts");

  events.clear();
  CallFrom(anna, second);
  Check(CallerSeenBy(anna) == "alice@127.0.0.3", "the call uses the chosen identity");
  Check(registrars[1].invites > 0 && registrars[0].invites == 0,
        "a call to another domain goes through the account's registrar");
  Check(GetText(Row(anna.id), {"accountId"}) == second &&
            GetText(FindEvent("call", "StreamsRunning", anna.id), {"accountId"}) == second,
        "the call and its events name the account");
  CheckError("removeAccount", AccountArg(second), "ACCOUNT_IN_USE", "an account in a call stays");
  CallFrom(ben, third);
  Check(CallerSeenBy(ben) == "bob@127.0.0.2" && GetText(Row(ben.id), {"accountId"}) == third, "another identity");
  Merge();
  Check(GetBool(Call("getConference"), {"joined"}) == 1, "calls of two accounts in one conference");
  EndAllCalls();
  Check(GetText(FindEvent("call", "Released", anna.id), {"accountId"}) == second, "until the call is released");

  // Incoming calls to each identity.
  accept_calls = false;
  for (const auto& [server, user, id] : {std::tuple<int, const char*, std::string>{0, "alice", first},
                                         {1, "alice", second}, {0, "bob", third}}) {
    events.clear();
    const auto uri = "sip:" + std::string(user) + "@127.0.0." + std::to_string(2 + server);
    auto* address = linphone_factory_create_address(linphone_factory_get(), uri.c_str());
    auto* call = linphone_call_ref(linphone_core_invite_address(anna.core, address));
    linphone_address_unref(address);
    const auto event = WaitEvent("call", "IncomingReceived");
    Check(GetText(event, {"accountId"}) == id, "an incoming call names its account: " + uri);
    const auto call_id = GetText(event, {"callId"});
    Call("rejectCall", Map({{"callId", String(call_id)}}));
    WaitEvent("call", "Released", call_id);
    linphone_call_unref(call);
    Pump(300);
  }
  accept_calls = true;

  // Removing the default account keeps the others, their credentials and a default.
  Check(linphone_core_get_default_account(host) != nullptr, "a default account");
  events.clear();
  Call("removeAccount", AccountArg(first));
  CheckError("addAccount", Account("alice", 0, "alice", "first-secret"), "UNREGISTER_PENDING",
             "blocked while unregistering");
  WaitRegistration(first, "Cleared", "the removal events name the account");
  Check(Eventually([] { return Accounts().size() == 2; }), "the account is gone");
  CheckError("removeAccount", AccountArg(first), "NOT_FOUND", "and unknown");
  Check(Credentials() == 2, "with its credential only");
  Check(linphone_core_get_default_account(host) != nullptr, "another account is the default");
  alice1 = count(1, "alice");
  bob = count(0, "bob-login");
  Call("refreshRegistration");
  Check(Eventually([&] { return count(1, "alice") > alice1 && count(0, "bob-login") > bob; }),
        "the others still authenticate");
  CallFrom(anna, second);
  CallFrom(ben, third);
  Merge();
  Check(GetBool(Call("getConference"), {"joined"}) == 1, "a conference after the default was removed");
  EndAllCalls();

  // No credential of the removed account is left to be used instead.
  events.clear();
  const auto wrong = Add(Account("alice", 0, "alice", "wrong-secret"));
  WaitRegistration(wrong, "Failed", "a wrong password fails");
  Call("removeAccount", AccountArg(wrong));
  Check(Eventually([] { return Accounts().size() == 2; }) && Credentials() == 2, "a failed account is removed");
  const auto again = Add(Account("alice", 0, "alice", "first-secret"));
  WaitRegistration(again, "Ok", "the identity can be added again");

  // register and unregister handle their own account only.
  registrar_reply = "SIP/2.0 200 OK\r\n";
  events.clear();
  Call("register", Map({{"identity", String("sip:host@127.0.0.2")},
                        {"registrar", String("sip:127.0.0.2:" + std::to_string(kRegistrarPort))},
                        {"username", String("host")},
                        {"password", String("unused")},
                        {"transport", String("udp")}}));
  accounts = Accounts();
  Check(accounts.size() == 4 && GetText(accounts[3], {"identity"}) == "sip:host@127.0.0.2",
        "the register account is listed");
  const auto registered = GetText(accounts[3], {"id"});
  WaitRegistration(registered, "Ok", "and its events name it");
  WaitAllOk();
  const int routed = registrars[0].invites + registrars[1].invites;
  CallFrom(anna, registered);
  Check(registrars[0].invites + registrars[1].invites == routed && CallerSeenBy(anna) == "host@127.0.0.2",
        "the register account keeps the SDK's routing");
  CheckError("unregister", Null(), "CALL_ACTIVE", "no unregister during a call of the register account");
  Call("removeAccount", AccountArg(third));
  Check(Eventually([] { return Accounts().size() == 3; }), "another account leaves during that call");
  EndAllCalls();
  CallFrom(anna, second);
  Call("unregister");
  Check(InState(anna.id, "StreamsRunning"), "a call of another account does not block unregister");
  WaitRegistration(registered, "Cleared", "until it is cleared");
  Check(Eventually([] { return Accounts().size() == 2; }), "unregister removes only that account");
  Call("unregister");
  Check(Accounts().size() == 2, "a second unregister does nothing");
  EndAllCalls();

  Call("removeAccount", AccountArg(second));
  Check(Eventually([] { return Accounts().size() == 1; }) && Credentials() == 1, "one account left");
  Call("dial", Map({{"uri", String(anna_uri)}}));
  Check(Eventually([] { return OneRunningCall(); }) &&
            Eventually([&] { return linphone_core_get_calls(anna.core) && CallerSeenBy(anna) == "alice@127.0.0.2"; }),
        "the only account is used without an ID");
  EndAllCalls();
  Call("removeAccount", AccountArg(again));
  Check(Eventually([] { return Accounts().empty(); }) && Credentials() == 0, "no account, no credential");
  CheckError("refreshRegistration", Null(), "NOT_REGISTERED", "nothing to refresh");
  TestLeaveInFlight();
  TestRemoving();
}

// --- Recording directory, ended calls, account options, timeout, mute ---------

std::vector<Value> Take() {
  const auto list = Call("takeEndedCalls");
  std::vector<Value> result;
  for (size_t i = 0; i < fl_value_get_length(list.get()); ++i) {
    result.emplace_back(fl_value_ref(fl_value_get_list_value(list.get(), i)), fl_value_unref);
  }
  return result;
}

Value HostAccount(const std::string& identity, const std::vector<std::pair<const char*, Value>>& extra) {
  auto account = Map({{"identity", String(identity)},
                      {"registrar", String("sip:127.0.0.2:" + std::to_string(kRegistrarPort))},
                      {"username", String("host")},
                      {"password", String("unused")},
                      {"transport", String("udp")}});
  for (const auto& [key, value] : extra) fl_value_set_string(account.get(), key, value.get());
  return account;
}

// Registers and returns the REGISTER that the registrar received.
std::string Register(const Value& account) {
  events.clear();
  const int count = register_count;
  Call("register", account);
  WaitEvent("registration", "Ok");
  Check(register_count > count, "the registrar received a REGISTER");
  return last_register;
}

void Unregister() {
  Call("unregister");
  if (!Eventually([] { return fl_value_get_length(Call("getAccounts").get()) == 0; })) Fail("unregister");
}

std::string Line(const std::string& message, const std::string& name) {
  const auto at = message.find("\r\n" + name + ":");
  return at == std::string::npos ? "" : message.substr(at + 2, message.find("\r\n", at + 2) - at - 2);
}

// The display name of the caller as the peer reads it.
std::string NameSeenBy(const Peer& peer) {
  const char* name = linphone_address_get_display_name(linphone_call_get_remote_address(PeerCall(peer)));
  return name ? name : "";
}

void TestAccountOptions() {
  auto& anna = peers[0];
  const std::string identity = "sip:host@127.0.0.2", name = "Jos\xc3\xa9 \"Q\" M\xc3\xbcller <x>";
  CheckError("register", HostAccount(identity, {{"expirySeconds", Int(0)}}), "INVALID_ARGUMENT", "a zero expiry");
  CheckError("addAccount", HostAccount(identity, {{"expirySeconds", Int(-5)}}), "INVALID_ARGUMENT",
             "a negative expiry");
  CheckError("addAccount", HostAccount(identity, {{"expirySeconds", Int(int64_t{1} << 31)}}), "INVALID_ARGUMENT",
             "an expiry above 32 bits");
  Check(fl_value_get_length(Call("getAccounts").get()) == 0, "which add nothing");

  auto sent = Register(HostAccount(identity, {}));
  std::printf("    %s\n    %s\n", Line(sent, "From").c_str(), Line(sent, "Contact").c_str());
  Check(sent.find("Expires: 3600") != std::string::npos || sent.find("expires=3600") != std::string::npos,
        "without an expiry, the SDK's default of 3600 s");
  Unregister();

  sent = Register(HostAccount(identity, {{"displayName", String(name)}, {"expirySeconds", Int(137)}}));
  std::printf("    %s\n    %s\n    %s\n", Line(sent, "From").c_str(), Line(sent, "Contact").c_str(),
              Line(sent, "Expires").c_str());
  Check(Line(sent, "Expires") == "Expires: 137" || Line(sent, "Contact").find("expires=137") != std::string::npos,
        "the registrar receives the expiry");
  auto* from = linphone_address_new(Line(sent, "From").substr(6, Line(sent, "From").find(";tag=") - 6).c_str());
  Check(from && linphone_address_get_display_name(from) &&
            std::string(linphone_address_get_display_name(from)) == name,
        "and the display name with quotes and non-ASCII text");
  linphone_address_unref(from);
  const auto rows = Call("getAccounts");
  Check(GetText(Value(fl_value_ref(fl_value_get_list_value(rows.get(), 0)), fl_value_unref), {"identity"}) ==
            identity,
        "getAccounts keeps the identity without the name");
  DialAndWait(anna);
  Check(NameSeenBy(anna) == name, "a call shows the display name");
  HangUp(anna.id);
  Unregister();

  // A name inside the identity is refused.
  CheckError("register", HostAccount("\"Name\" <" + identity + ">", {{"displayName", String("Explicit")}}),
             "INVALID_ARGUMENT", "identity stays a plain SIP URI");
  Register(HostAccount(identity, {{"displayName", String("Explicit")}}));
}

bool IsGenerated(const std::string& path, const std::string& directory) {
  const std::string start = directory + "/call-";
  return path.size() > start.size() + 4 && path.rfind(start, 0) == 0 &&
         path.compare(path.size() - 4, 4, ".wav") == 0 && path.find('/', start.size()) == std::string::npos;
}

bool Exists(const std::string& path) { return g_file_test(path.c_str(), G_FILE_TEST_EXISTS); }

void TestRecordingDirectory() {
  auto &anna = peers[0], &ben = peers[1];
  const std::string directory = work + "/calls";
  if (g_mkdir(directory.c_str(), 0700) != 0) Fail("make the recording directory");
  const std::string dotted = work + "/x.wav.d";
  if (g_mkdir(dotted.c_str(), 0700) != 0) Fail("make a directory");
  CheckError("setRecordingDirectory", Map({{"directoryPath", String(dotted)}}), "INVALID_RECORDING_PATH",
             "a directory with .wav in its path");
  Call("setRecordingDirectory", Map({{"directoryPath", String(directory)}}));
  Take();

  DialAndWait(anna);
  const auto path = GetText(Row(anna.id), {"recordFilePath"});
  std::printf("    armed: %s\n", path.c_str());
  Check(IsGenerated(path, directory), "a dialed call is armed with a new name");
  Check(!Exists(path), "without creating the file");
  Call("startRecording", Map({{"callId", String(anna.id)}, {"filePath", String(path)}}));
  Pump(1500);
  Call("stopRecording", Map({{"callId", String(anna.id)}}));
  Check(Exists(path), "startRecording records into it");
  HangUp(anna.id);
  auto ended = Take();
  Check(ended.size() == 1 && GetText(ended[0], {"recordFilePath"}) == path, "the ended call names the recording");

  DialAndWait(anna);
  const auto unused = GetText(Row(anna.id), {"recordFilePath"});
  Check(IsGenerated(unused, directory) && unused != path, "each call has its own name");
  HangUp(anna.id);
  ended = Take();
  Check(ended.size() == 1 && !Get(ended[0], {"recordFilePath"}) && !Exists(unused),
        "an armed call that was not recorded has no file");

  const std::string explicit_path = work + "/explicit.wav";
  Call("dialCall", Map({{"uri", String("sip:anna@127.0.0.1:" + std::to_string(anna.port))},
                        {"recordFilePath", String(explicit_path)}}));
  const auto dialed = Call("getCalls");
  Check(GetText(Value(fl_value_ref(fl_value_get_list_value(dialed.get(), 0)), fl_value_unref),
                {"recordFilePath"}) == explicit_path,
        "an explicit path wins and is reported");
  Check(Eventually([] { return OneRunningCall(); }), "which connects");
  EndAllCalls();

  // Both ways to answer.
  accept_calls = true;
  for (const char* method : {"answerCall", "answer"}) {
    events.clear();
    auto* call = CallHost(ben);
    const auto id = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
    Check(!Get(Row(id), {"recordFilePath"}), "a ringing call is not armed yet");
    Call(method, std::string(method) == "answer" ? Null() : Map({{"callId", String(id)}}));
    WaitEvent("call", "StreamsRunning", id);
    const auto armed = GetText(Row(id), {"recordFilePath"});
    Check(IsGenerated(armed, directory) && !Exists(armed), std::string(method) + " arms the call");
    HangUp(id);
    linphone_call_unref(call);
    Pump(300);
  }

  if (g_rename(directory.c_str(), (directory + ".gone").c_str()) != 0) Fail("move the recording directory");
  DialAndWait(anna);
  Check(!Get(Row(anna.id), {"recordFilePath"}), "without the directory the call proceeds unarmed");
  HangUp(anna.id);
  if (g_mkdir(directory.c_str(), 0700) != 0) Fail("make the recording directory again");
  Call("setRecordingDirectory", Map({{"directoryPath", Null()}}));
  DialAndWait(anna);
  Check(!Get(Row(anna.id), {"recordFilePath"}), "null turns it off");
  HangUp(anna.id);
  Take();
}

void TestEndedCalls() {
  auto& anna = peers[0];
  accept_calls = false;
  events.clear();
  const auto before = static_cast<int64_t>(std::time(nullptr)) * 1000;
  Dial(anna);
  WaitEvent("call", "OutgoingRinging", anna.id);
  Pump(2500);
  Check(GetInt(Row(anna.id), {"durationMs"}) == 0, "no duration before the answer");
  const auto started = GetInt(Row(anna.id), {"startedAtMs"});
  Check(started >= before && started <= before + 1000, "startedAt is when the call was made");
  linphone_call_accept(PeerCall(anna));
  accept_calls = true;
  WaitEvent("call", "StreamsRunning", anna.id);
  Pump(4000);
  const auto live = GetInt(Row(anna.id), {"durationMs"});
  std::printf("    live duration after 4 s: %lld ms\n", static_cast<long long>(live));
  Check(live >= 3000 && live <= 5000, "the duration counts the connected time only");
  Check(Take().empty(), "a live call is not ended");

  // Take from inside the End event itself.
  std::vector<Value> taken;
  int seen_at_end = -1;
  on_event = [&](const Value& event) {
    if (GetText(event, {"kind"}) != "call" || GetText(event, {"state"}) != "End" || seen_at_end >= 0) return;
    const auto outer = response;
    taken = Take();
    seen_at_end = static_cast<int>(taken.size());
    response = outer;
  };
  HangUp(anna.id);
  on_event = nullptr;
  Check(seen_at_end == 1, "the entry is there when the End event is sent");
  std::printf("    %s\n", Show(taken[0]).c_str());
  Check(GetText(taken[0], {"id"}) == anna.id && GetText(taken[0], {"direction"}) == "outgoing" &&
            GetText(taken[0], {"remoteUri"}).rfind("sip:anna@", 0) == 0 && !GetText(taken[0], {"accountId"}).empty(),
        "who it was");
  const auto duration = GetInt(taken[0], {"durationMs"});
  Check(duration >= 3000 && duration <= 5000 && duration >= live && GetInt(taken[0], {"startedAtMs"}) == started,
        "when it started and how long it was connected");
  Check(GetText(taken[0], {"outcome"}) == "Success" && !Get(taken[0], {"recordFilePath"}), "how it went");
  Check(Take().empty(), "each call is returned once, and Released adds nothing");

  // A failed call, and an incoming one that the caller cancels.
  accept_calls = false;
  events.clear();
  Dial(anna);
  WaitEvent("call", "OutgoingRinging", anna.id);
  linphone_call_decline(PeerCall(anna), LinphoneReasonBusy);
  WaitEvent("call", "Released", anna.id);
  events.clear();
  auto* call = CallHost(anna);
  const auto missed = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
  linphone_call_terminate(call);
  WaitEvent("call", "Released", missed);
  linphone_call_unref(call);
  accept_calls = true;
  auto ended = Take();
  Check(ended.size() == 2 && GetText(ended[0], {"id"}) == anna.id && GetText(ended[1], {"id"}) == missed,
        "oldest first");
  Check(GetInt(ended[0], {"durationMs"}) == 0 && GetInt(ended[0], {"result", "sipCode"}) == 486 &&
            GetText(ended[0], {"result", "reason"}) == "Busy",
        "a failed call has no duration and tells why");
  Check(GetText(ended[1], {"direction"}) == "incoming" && GetText(ended[1], {"outcome"}) == "Missed" &&
            GetInt(ended[1], {"durationMs"}) == 0,
        "a missed call");

  // Hidden by do not disturb.
  Call("setDoNotDisturb", Map({{"enabled", Bool(true)}}));
  peer_reason = LinphoneReasonNone;
  call = CallHost(anna);
  Check(Eventually([] { return peer_reason == LinphoneReasonBusy; }), "do not disturb declines");
  Pump(500);
  linphone_call_unref(call);
  Call("setDoNotDisturb", Map({{"enabled", Bool(false)}}));
  Check(Take().empty(), "a hidden call is not listed");

  // At most the last 100.
  accept_calls = false;
  std::vector<std::string> ids;
  for (int i = 0; i < 103; ++i) {
    events.clear();
    Dial(anna);
    ids.push_back(anna.id);
    // Only then can the caller cancel at once.
    WaitEvent("call", "OutgoingRinging", anna.id);
    Call("hangUpCall", Map({{"callId", String(anna.id)}}));
    WaitEvent("call", "Released", anna.id);
  }
  if (!Eventually([&] { return !linphone_core_get_calls(anna.core); })) Fail("the peer's calls end");
  accept_calls = true;
  ended = Take();
  Check(ended.size() == 100 && GetText(ended.front(), {"id"}) == ids[3] && GetText(ended.back(), {"id"}) == ids.back(),
        "only the last 100 are kept");
}

void TestIncomingTimeout() {
  auto& anna = peers[0];
  Check(linphone_core_get_inc_timeout(host) == 30, "the default is 30 s");
  Call("setIncomingCallTimeout", Map({{"seconds", Int(3)}}));
  Check(linphone_core_get_inc_timeout(host) == 3, "the timeout reaches the SDK");
  events.clear();
  Take();
  peer_sip_code = 0;
  peer_reason = LinphoneReasonNone;
  auto* call = CallHost(anna);
  const auto id = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
  const auto from = std::chrono::steady_clock::now();
  if (!Eventually([] { return peer_reason != LinphoneReasonNone; })) Fail("the unanswered call ends");
  const auto rang = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - from);
  std::printf("    rang %lld ms, answer %d\n", static_cast<long long>(rang.count()), peer_sip_code);
  Check(rang.count() >= 2500 && rang.count() <= 5500, "after the timeout");
  Check(peer_sip_code == 486 && peer_reason == LinphoneReasonBusy, "the caller receives 486 Busy Here");
  WaitEvent("call", "Released", id);
  linphone_call_unref(call);
  const auto ended = Take();
  Check(ended.size() == 1 && GetText(ended[0], {"outcome"}) == "Missed", "and the call counts as missed");
}

void TestCallMicrophone() {
  auto &anna = peers[0], &ben = peers[1];
  const auto mute = [](const std::string& id, bool muted) {
    Call("setCallMicrophoneMuted", Map({{"callId", String(id)}, {"muted", Bool(muted)}}));
  };
  const auto muted = [](const std::string& id) { return GetBool(Row(id), {"microphoneMuted"}); };
  // Changing the gain sets the Core's microphone switch again.
  const auto gain = [](double decibels) { Call("setMicrophoneGain", Map({{"decibels", Float(decibels)}})); };

  DialAndWait(anna);
  Check(muted(anna.id) == 0, "a call starts with the microphone on");
  CheckPeer(anna, kHostTone, true, "anna hears the host");
  CheckError("setCallMicrophoneMuted", Map({{"callId", String(anna.id)}}), "INVALID_ARGUMENT", "muted is required");
  mute(anna.id, true);
  Check(muted(anna.id) == 1, "the snapshot says muted");
  CheckPeer(anna, kHostTone, false, "anna does not hear the muted host");
  gain(-1);
  CheckPeer(anna, kHostTone, false, "a Core microphone update keeps the mute");
  Call("holdCall", Map({{"callId", String(anna.id)}}));
  WaitEvent("call", "Paused", anna.id);
  Check(muted(anna.id) == 1, "still muted while held");
  gain(0);
  events.clear();
  Call("resumeCall", Map({{"callId", String(anna.id)}}));
  WaitEvent("call", "StreamsRunning", anna.id);
  Check(muted(anna.id) == 1, "still muted after resume");
  CheckPeer(anna, kHostTone, false, "and anna still hears nothing");

  // Only this call. The second call holds the first one.
  DialAndWait(ben);
  Check(muted(ben.id) == 0 && muted(anna.id) == 1, "the other call is not muted");
  CheckPeer(ben, kHostTone, true, "ben hears the host");
  // A held call can be muted and unmuted.
  mute(anna.id, false);
  Check(muted(anna.id) == 0, "unmute while held");
  mute(anna.id, true);
  HangUp(ben.id);
  Call("resumeCall", Map({{"callId", String(anna.id)}}));
  Check(Eventually([&] { return InState(anna.id, "StreamsRunning"); }), "resume anna");
  CheckPeer(anna, kHostTone, false, "muted while held stays muted");
  mute(anna.id, false);
  CheckPeer(anna, kHostTone, true, "unmuted again");

  // On Linux, mute writes the same flag of the current call: the last request wins.
  Call("mute", Map({{"muted", Bool(true)}}));
  Check(muted(anna.id) == 1, "mute sets the current call's flag");
  CheckPeer(anna, kHostTone, false, "and silences it");
  mute(anna.id, false);
  CheckPeer(anna, kHostTone, true, "the later unmute wins");
  mute(anna.id, true);
  Call("mute", Map({{"muted", Bool(false)}}));
  Check(muted(anna.id) == 0, "and so does a later mute(false)");
  CheckPeer(anna, kHostTone, true, "anna hears the host");
  HangUp(anna.id);

  // The Core's microphone switch, which mute uses on Windows, and the call's
  // own: the peer hears the host only when neither is muted.
  const auto core_microphone = [](bool on) {
    linphone_sdk_flutter::SetCoreMicrophoneEnabled(host, nullptr, on);
  };
  DialAndWait(anna);
  core_microphone(false);
  Check(muted(anna.id) == 0, "the Core switch does not set the call's flag");
  CheckPeer(anna, kHostTone, false, "but silences the call");
  mute(anna.id, true);
  core_microphone(true);
  Check(muted(anna.id) == 1, "nor does it clear it");
  CheckPeer(anna, kHostTone, false, "so the call stays muted");
  core_microphone(false);
  mute(anna.id, false);
  CheckPeer(anna, kHostTone, false, "unmuting the call does not override the Core switch");
  core_microphone(true);
  CheckPeer(anna, kHostTone, true, "anna hears the host when neither is muted");
  HangUp(anna.id);

  // Muted before there is any answer, incoming and outgoing.
  for (const bool early : {false, true}) {
    events.clear();
    auto* call = CallHost(anna);
    const auto id = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
    mute(id, true);
    Check(muted(id) == 1, "a ringing call can be muted");
    if (early) gain(-1);
    else gain(0);
    Check(muted(id) == 1, "and stays muted while it rings");
    Call("answerCall", Map({{"callId", String(id)}}));
    WaitEvent("call", "StreamsRunning", id);
    Pump(2000);
    Check(muted(id) == 1, "and after the answer");
    CheckPeer(anna, kHostTone, false, "anna never hears the host");
    mute(id, false);
    CheckPeer(anna, kHostTone, true, "until it is unmuted");
    HangUp(id);
    linphone_call_unref(call);
    Pump(300);
  }
  // An INVITE without SDP: the call has no audio stream until it is answered.
  linphone_core_enable_sdp_200_ack(anna.core, TRUE);
  events.clear();
  auto* offerless = CallHost(anna);
  const auto late = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
  mute(late, true);
  Check(muted(late) == 1, "a ringing call without media can be muted");
  gain(-1);
  Check(muted(late) == 1, "and stays muted through a Core microphone update");
  Call("answerCall", Map({{"callId", String(late)}}));
  WaitEvent("call", "StreamsRunning", late);
  Pump(2000);
  Check(muted(late) == 1, "and after the answer");
  CheckPeer(anna, kHostTone, false, "anna never hears the host");
  mute(late, false);
  CheckPeer(anna, kHostTone, true, "until it is unmuted");
  HangUp(late);
  linphone_call_unref(offerless);
  linphone_core_enable_sdp_200_ack(anna.core, FALSE);
  Pump(300);

  accept_calls = false;
  events.clear();
  Dial(anna);
  WaitEvent("call", "OutgoingRinging", anna.id);
  mute(anna.id, true);
  gain(-1);
  Check(muted(anna.id) == 1, "a call that is not answered yet can be muted");
  linphone_call_accept(PeerCall(anna));
  accept_calls = true;
  WaitEvent("call", "StreamsRunning", anna.id);
  Pump(2000);
  CheckPeer(anna, kHostTone, false, "and is muted when it connects");
  Check(muted(anna.id) == 1, "as the snapshot says");
  gain(0);

  // The conference's microphone rules for its calls.
  DialAndWait(ben);
  const auto id = Merge();
  Check(muted(anna.id) == 0 && muted(ben.id) == 0, "merging clears the call's mute");
  CheckPeer(anna, kHostTone, true, "anna hears the host in the conference");
  CheckError("setCallMicrophoneMuted", Map({{"callId", String(anna.id)}, {"muted", Bool(true)}}),
             "INVALID_CALL_STATE", "a conference call has no own mute");
  const auto member = Map({{"conferenceId", String(id)}, {"callId", String(ben.id)}});
  Call("removeConferenceCall", member);
  Check(Eventually([&] { return InState(ben.id, "Paused"); }), "remove ben");
  mute(ben.id, true);
  Call("addConferenceCall", member);
  Check(Eventually([&] { return GetBool(Call("getConference"), {"joined"}) == 1; }), "ben is back");
  Check(muted(ben.id) == 0, "adding a muted call clears its mute");
  Pump(2000);
  CheckPeer(ben, kHostTone, true, "ben hears the host");
  Call("endConference", Map({{"conferenceId", String(id)}}));
  if (!Eventually([] { return fl_value_get_length(Call("getCalls").get()) == 0; })) Fail("end the conference");
}

void TestSoftphone() {
  Call("setUserAgent", Map({{"name", String("LabPhone")}, {"version", String("1")}}));
  host = last_started;
  linphone_core_enable_ipv6(host, FALSE);
  linphone_core_enable_echo_cancellation(host, FALSE);
  registrar_reply = "SIP/2.0 200 OK\r\n";
  const auto capabilities = Show(Call("getManagedCapabilities"));
  for (const char* name : {"recordingDirectory", "endedCalls", "accountOptions", "incomingCallTimeout",
                           "callMicrophone"}) {
    Check(capabilities.find(name) != std::string::npos, std::string("capability ") + name);
  }
  TestAccountOptions();  // Leaves the account registered.
  TestRecordingDirectory();
  TestEndedCalls();
  TestIncomingTimeout();
  TestCallMicrophone();

  // Shutdown drops the settings and the ended calls.
  const std::string directory = work + "/calls";
  Call("setRecordingDirectory", Map({{"directoryPath", String(directory)}}));
  DialAndWait(peers[0]);
  Call("shutdown");
  Check(Take().empty(), "no ended calls after shutdown");
  EndAllCalls();
  Call("setUserAgent", Map({{"name", String("LabPhone")}, {"version", String("1")}}));
  host = last_started;
  Check(linphone_core_get_inc_timeout(host) == 30, "shutdown ends the timeout");
  linphone_core_enable_ipv6(host, FALSE);
  linphone_core_enable_echo_cancellation(host, FALSE);
  Register(HostAccount("sip:host@127.0.0.2", {}));
  DialAndWait(peers[0]);
  Check(!Get(Row(peers[0].id), {"recordFilePath"}), "and the recording directory");
  HangUp(peers[0].id);
}

#include "verify_wave_a.h"

int default_log_lines = 0;
void OnDefaultLog(const char*, BctbxLogLevel, const char*, va_list) { ++default_log_lines; }

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2 || argc > 3) Fail("usage: verify_plugin <work-directory> [base|signalling|media|network]");
  work = argv[1];
  const std::string group = argc == 3 ? argv[2] : "";
  if (!group.empty() && group != "base" && group != "signalling" && group != "media" && group != "network") {
    Fail("unknown group " + group);
  }
  const auto runs = [&](const char* name) { return group.empty() || group == name; };
  speaker.path = work + "/speaker.raw";
  bell.path = work + "/bell.raw";
  // The app's own log output: it must keep working. The first Core of a process
  // replaces it, so create one before.
  auto* first = StartCore(25070, "sip:first@127.0.0.1");
  linphone_core_stop(first);
  linphone_core_unref(first);
  last_started = nullptr;
  bctbx_set_log_handler(&OnDefaultLog);
  messenger = FL_BINARY_MESSENGER(g_object_new(test_messenger_get_type(), nullptr));
  auto* registrar = FL_PLUGIN_REGISTRAR(g_object_new(test_registrar_get_type(), nullptr));
  linphone_sdk_flutter_linux_plugin_register_with_registrar(registrar);
  Invoke("linphone_sdk_flutter/events", "listen", Null());
  iterate_cores = [] {
    while (g_main_context_iteration(nullptr, FALSE)) {
    }
    for (auto& peer : peers) {
      if (peer.core) linphone_core_iterate(peer.core);
    }
    for (auto& registrar : registrars) registrar.Serve();
    proxy.Serve();
  };
  if (runs("base")) {
    TestBeforeStart();
    TestSettings();
  } else {
    Call("setUserAgent", Map({{"name", String("LabPhone")}, {"version", String("1")}}));
    host = last_started;
  }
  auto* callbacks = linphone_factory_create_core_cbs(linphone_factory_get());
  linphone_core_cbs_set_call_state_changed(callbacks, &OnCall);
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
  last_started = host;
  // Tones are judged by level, so keep the echo canceller from changing them.
  linphone_core_enable_echo_cancellation(host, FALSE);
  // Loopback is IPv4 only, and a machine without IPv6 cannot open the default
  // listening points.
  linphone_core_enable_ipv6(host, FALSE);
  if (runs("base")) {
    TestPlayback();
    TestRegistration();
    TestIncoming();
    TestCall();
    TestConference();
    Check(default_log_lines > 0, "the default log output still works");
    Call("shutdown");
    Check(fl_value_get_type(Call("getConferenceAudioSummary").get()) == FL_VALUE_TYPE_NULL, "no summary after shutdown");
    TestAccounts();
    Call("shutdown");
    TestSoftphone();
    Call("shutdown");
  }
  if (runs("signalling")) TestSignalling();
  if (runs("media")) TestMedia();
  if (runs("network")) TestNetwork();
  Call("shutdown");
  for (auto& peer : peers) {
    linphone_core_stop(peer.core);
    linphone_core_unref(peer.core);
  }
  linphone_core_cbs_unref(callbacks);
  std::printf("PASS: the %s checks of the compiled plugin.\n", group.empty() ? "base, signalling, media and network"
                                                                          : group.c_str());
  return 0;
}
