// Drives the compiled Linux plugin through its method and event channels, with
// a stand-in for Flutter's messenger. The other phones are plain SDK Cores in
// this process. Run through verify_plugin.sh.
#include <bctoolbox/logging.h>
#include <dlfcn.h>
#include <flutter_linux/flutter_linux.h>
#include <ortp/rtpsession.h>

#include <map>
#include <memory>
#include <optional>

#include "../linux/managed_settings.h"
#include "linphone_sdk_flutter_linux/linphone_sdk_flutter_linux_plugin.h"
#include "loopback.h"

namespace {

using Value = std::shared_ptr<FlValue>;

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

void OnCall(LinphoneCore*, LinphoneCall* call, LinphoneCallState state, const char*) {
  if (state == LinphoneCallStateIncomingReceived && accept_calls) linphone_call_accept(call);
  if (state == LinphoneCallStateError || state == LinphoneCallStateEnd) {
    peer_reason = linphone_call_get_reason(call);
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
  Check(GetInt(event, {"result", "sipCode"}) == 403 && GetText(event, {"result", "reason"}) == "Forbidden",
        "the event tells why registration failed");
  Check(Show(event).find("phrase") == std::string::npos, "without the server's words");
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
  Pump(500);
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

int default_log_lines = 0;
void OnDefaultLog(const char*, BctbxLogLevel, const char*, va_list) { ++default_log_lines; }

}  // namespace

int main(int argc, char** argv) {
  if (argc != 2) Fail("usage: verify_plugin <work-directory>");
  work = argv[1];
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
  };
  TestBeforeStart();
  TestSettings();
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
  TestPlayback();
  TestRegistration();
  TestIncoming();
  TestCall();
  TestConference();
  Check(default_log_lines > 0, "the default log output still works");
  Call("shutdown");
  Check(fl_value_get_type(Call("getConferenceAudioSummary").get()) == FL_VALUE_TYPE_NULL, "no summary after shutdown");
  for (auto& peer : peers) {
    linphone_core_stop(peer.core);
    linphone_core_unref(peer.core);
  }
  linphone_core_cbs_unref(callbacks);
  std::puts("PASS: settings, playback, ringtone, call details, conference microphone and audio summary of the compiled plugin.");
  return 0;
}
