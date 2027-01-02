#include "include/linphone_sdk_flutter_linux/linphone_sdk_flutter_linux_plugin.h"

#include "accounts.h"
#include "call_details.h"
#include "conference_audio_summary.h"
#include "incoming_call_policy.h"
#include "local_conference.h"
#include "log_relay.h"
#include "managed_settings.h"
#include "sip_contract.h"
#include "sip_rules.h"

#include <bctoolbox/list.h>
#include <bctoolbox/port.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstring>
#include <deque>
#include <fstream>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {

constexpr char kMethods[] = "linphone_sdk_flutter/methods";
constexpr char kEvents[] = "linphone_sdk_flutter/events";
constexpr char kSdkVersion[] = "5.5.49";
constexpr guint kIterateIntervalMs = 20;
constexpr size_t kMaxCalls = 8;
constexpr gint64 kUnregisterTimeoutUs = 8 * G_USEC_PER_SEC;

template <typename T, void (*Unref)(T*)>
using LinphonePtr = std::unique_ptr<T, decltype(Unref)>;

using linphone_sdk_flutter::AccountRouting;
using linphone_sdk_flutter::AddConferenceCall;
using linphone_sdk_flutter::AudioRouteName;
using linphone_sdk_flutter::CallDetails;
using linphone_sdk_flutter::CallDurationMs;
using linphone_sdk_flutter::CallStartedAtMs;
using linphone_sdk_flutter::CanHoldRecordings;
using linphone_sdk_flutter::CleanUtf8;
using linphone_sdk_flutter::ConferenceAudioMonitor;
using linphone_sdk_flutter::ConferenceHasRemote;
using linphone_sdk_flutter::ConferenceSpeakers;
using linphone_sdk_flutter::CreateLocalConference;
using linphone_sdk_flutter::FilePlayback;
using linphone_sdk_flutter::HasSameRemote;
using linphone_sdk_flutter::HasWavExtension;
using linphone_sdk_flutter::IsExtraHeader;
using linphone_sdk_flutter::IsHeaderName;
using linphone_sdk_flutter::IsOneLine;
using linphone_sdk_flutter::IsProxyUri;
using linphone_sdk_flutter::IsRingingIncomingCall;
using linphone_sdk_flutter::IsTurnHost;
using linphone_sdk_flutter::IsUserAgentToken;
using linphone_sdk_flutter::JoinLocalMixer;
using linphone_sdk_flutter::JoiningInterruptsRecording;
using linphone_sdk_flutter::kMaxEndedCalls;
using linphone_sdk_flutter::LeaveLocalMixer;
using linphone_sdk_flutter::LocalConferenceSnapshot;
using linphone_sdk_flutter::LogEntry;
using linphone_sdk_flutter::LogLevelName;
using linphone_sdk_flutter::LogRelay;
using linphone_sdk_flutter::MergeCalls;
using linphone_sdk_flutter::ReadCallDetails;
using linphone_sdk_flutter::ReadLegStatistics;
using linphone_sdk_flutter::ReadLocalConference;
using linphone_sdk_flutter::ReadSipResult;
using linphone_sdk_flutter::Ringtone;
using linphone_sdk_flutter::SetMixerMicrophoneMuted;
using linphone_sdk_flutter::SipResult;
using linphone_sdk_flutter::StartConferenceRecorder;
using linphone_sdk_flutter::StopConferenceRecorder;
using linphone_sdk_flutter::RemoveConferenceCall;
using linphone_sdk_flutter::ShouldAutoDeclineIncomingCall;
using linphone_sdk_flutter::SipAccountEntry;
using linphone_sdk_flutter::SipAccounts;
using linphone_sdk_flutter::TurnServer;
using linphone_sdk_flutter_linux::CallName;
using linphone_sdk_flutter_linux::IsSipUri;
using linphone_sdk_flutter_linux::RegistrationName;

FlValue* Argument(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  return fl_value_lookup_string(args, key);
}

const char* StringArgument(FlValue* args, const char* key) {
  FlValue* value = Argument(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  const char* const text = fl_value_get_string(value);
  return text[0] == '\0' ? nullptr : text;
}

void Fail(FlMethodCall* call, const char* code, const char* message) {
  fl_method_call_respond_error(call, code, message, nullptr, nullptr);
}

void Success(FlMethodCall* call) {
  fl_method_call_respond_success(call, nullptr, nullptr);
}

// Leaves the key out when the value is missing.
void SetOptional(FlValue* map, const char* key, const std::optional<int64_t>& value) {
  if (value) fl_value_set_string_take(map, key, fl_value_new_int(*value));
}

void SetOptional(FlValue* map, const char* key, const std::optional<double>& value) {
  if (value) fl_value_set_string_take(map, key, fl_value_new_float(*value));
}

void SetOptional(FlValue* map, const char* key, const char* value) {
  if (value && *value) fl_value_set_string_take(map, key, fl_value_new_string(value));
}

void SetResult(FlValue* map, const SipResult& result) {
  if (result.empty()) return;
  FlValue* value = fl_value_new_map();
  if (result.sip_code > 0) {
    fl_value_set_string_take(value, "sipCode", fl_value_new_int(result.sip_code));
  }
  SetOptional(value, "reason", result.reason);
  SetOptional(value, "message", result.message.c_str());
  if (result.retry_after_seconds > 0) {
    fl_value_set_string_take(value, "retryAfterSeconds",
                             fl_value_new_int(result.retry_after_seconds));
  }
  fl_value_set_string_take(map, "result", value);
}

void AddDetails(FlValue* map, const CallDetails& details) {
  FlValue* value = fl_value_new_map();
  if (details.remote_held) {
    fl_value_set_string_take(value, "remoteHeld", fl_value_new_bool(*details.remote_held));
  }
  if (details.transfer_state) SetOptional(value, "transferState", CallName(*details.transfer_state));
  SetOptional(value, "outcome", details.outcome);
  SetResult(value, details.result);
  SetOptional(value, "inputDeviceId", details.input_device_id.c_str());
  SetOptional(value, "outputDeviceId", details.output_device_id.c_str());
  fl_value_set_string_take(map, "details", value);
}

using Headers = std::vector<std::pair<std::string, std::string>>;

// The optional headers argument: a map of header names to values. No value when
// one of them may not go into a SIP request.
std::optional<Headers> HeadersArgument(FlValue* args) {
  FlValue* map = Argument(args, "headers");
  Headers headers;
  if (map == nullptr || fl_value_get_type(map) == FL_VALUE_TYPE_NULL) return headers;
  if (fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return std::nullopt;
  for (size_t i = 0; i < fl_value_get_length(map); ++i) {
    FlValue* name = fl_value_get_map_key(map, i);
    FlValue* value = fl_value_get_map_value(map, i);
    if (fl_value_get_type(name) != FL_VALUE_TYPE_STRING ||
        fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
      return std::nullopt;
    }
    const std::string_view text(fl_value_get_string(value));
    if (!IsExtraHeader(fl_value_get_string(name), text)) return std::nullopt;
    headers.emplace_back(fl_value_get_string(name), text);
  }
  return headers;
}

constexpr char kBadHeaders[] =
    "Use header names that the SIP stack does not write itself and values on one line.";

bool IsLive(LinphoneCallState state) {
  switch (state) {
    case LinphoneCallStateEnd:
    case LinphoneCallStateError:
    case LinphoneCallStateReleased:
      return false;
    default:
      return true;
  }
}

bool CanJoin(LinphoneCall* call) {
  const auto state = linphone_call_get_state(call);
  return state == LinphoneCallStateStreamsRunning || state == LinphoneCallStatePaused;
}

const char* ConferenceName(LinphoneConferenceState state) {
#define CONF_STATE(name) case LinphoneConferenceState##name: return #name;
  switch (state) {
    CONF_STATE(None)
    CONF_STATE(Instantiated)
    CONF_STATE(CreationPending)
    CONF_STATE(Created)
    CONF_STATE(CreationFailed)
    CONF_STATE(TerminationPending)
    CONF_STATE(Terminated)
    CONF_STATE(TerminationFailed)
    CONF_STATE(Deleted)
  }
#undef CONF_STATE
  return nullptr;
}

bool IsClosedConference(LinphoneConferenceState state) {
  return state == LinphoneConferenceStateCreationFailed ||
         state == LinphoneConferenceStateTerminated ||
         state == LinphoneConferenceStateDeleted;
}

bool IsRecording(const LinphoneCall* call) {
  // This is the pinned SDK's replacement for the deprecated Call getter.
  // Call::getParams() and Call::isRecording() both read getMediaParams().
  const auto* params = linphone_call_get_params(call);
  return params && linphone_call_params_is_recording(params);
}

void AddRemoteIdentity(FlValue* event, LinphoneCall* call) {
  const LinphoneAddress* remote = linphone_call_get_remote_address(call);
  if (!remote) return;
  const char* name = linphone_address_get_display_name(remote);
  if (name && *name) {
    fl_value_set_string_take(event, "remoteDisplayName", fl_value_new_string(name));
  }
  LinphonePtr<LinphoneAddress, linphone_address_unref> cleaned(
      linphone_address_clone(remote), linphone_address_unref);
  if (!cleaned) return;
  linphone_address_set_password(cleaned.get(), nullptr);
  linphone_address_clean(cleaned.get());
  auto* uri = linphone_address_as_string_uri_only(cleaned.get());
  if (uri && *uri) {
    fl_value_set_string_take(event, "remoteUri", fl_value_new_string(uri));
  }
  if (uri) bctbx_free(uri);
}

bool IsRecordPath(const char* path) {
  if (path == nullptr || !g_path_is_absolute(path)) return false;
  const std::string_view value(path);
  if (value.size() <= 4 || value.substr(value.size() - 4) != ".wav") return false;
  g_autofree char* parent = g_path_get_dirname(path);
  struct stat existing {};
  return g_file_test(parent, G_FILE_TEST_IS_DIR) && access(parent, W_OK) == 0 &&
         lstat(path, &existing) != 0 && errno == ENOENT;
}

// Whether armed recordings can go into this directory.
bool IsRecordingDirectory(const char* path) {
  return path != nullptr && g_path_is_absolute(path) && CanHoldRecordings(path) &&
         g_file_test(path, G_FILE_TEST_IS_DIR) && access(path, W_OK | X_OK) == 0;
}

// Creates the empty file exclusively, so that the SDK never opens a foreign one.
bool ReserveRecording(const char* path) {
  const int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (fd < 0) return false;
  close(fd);
  return true;
}

bool RecordingHasPayload(const char* path) {
  struct stat file {};
  // Check the actual, finalized WAV rather than trusting the SDK state flag.
  const int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return false;
  char header[12];
  const bool result = fstat(fd, &file) == 0 && S_ISREG(file.st_mode) &&
                      file.st_size > 44 && read(fd, header, sizeof(header)) == sizeof(header) &&
                      std::memcmp(header, "RIFF", 4) == 0 &&
                      std::memcmp(header + 8, "WAVE", 4) == 0;
  close(fd);
  return result;
}

// The sample rate of an existing WAV file that the SDK can play.
std::optional<int> PlayableWavRate(const char* path) {
  if (path == nullptr || !g_path_is_absolute(path) || !HasWavExtension(path) ||
      !g_file_test(path, G_FILE_TEST_IS_REGULAR)) {
    return std::nullopt;
  }
  std::ifstream file(path, std::ios::binary);
  return file ? linphone_sdk_flutter::ReadWavSampleRate(file) : std::nullopt;
}

// Reject Java/JNI even if the runtime loader substituted a same-soname SDK.
bool HasStandaloneSdk() {
  Dl_info info{};
  if (dladdr(reinterpret_cast<const void*>(linphone_core_get_version), &info) == 0 ||
      info.dli_fname == nullptr) {
    return false;
  }
  void* handle = dlopen(info.dli_fname, RTLD_LAZY | RTLD_NOLOAD);
  if (handle == nullptr) return false;
  const bool standalone = dlsym(handle, "JNI_OnLoad") == nullptr;
  dlclose(handle);
  return standalone;
}

// Both channel handlers retain a shared session. The session only holds a weak
// reference back to the event channel, so engine teardown can release it.
struct Session {
  LinphoneCore* core = nullptr;
  LinphoneCoreCbs* callbacks = nullptr;
  SipAccounts accounts;
  guint iterate = 0;
  bool listened = false;
  bool replay = false;
  bool do_not_disturb = false;
  bool ringer_selected = false;
  bool audio_route_changed = false;
  Ringtone ringtone;
  FilePlayback playback;
  ConferenceAudioMonitor audio_monitor;
  ConferenceSpeakers speakers;
  LogRelay logs;
  std::string id_prefix;
  unsigned long long next_id = 1;
  std::unordered_map<LinphoneCall*, std::string> call_ids;
  // Kept per call, so that a call keeps its account ID until it is released.
  std::unordered_map<LinphoneCall*, std::string> call_accounts;
  std::unordered_set<LinphoneCall*> dnd_calls;
  // Muted one by one. Without an audio stream, as after an INVITE without SDP,
  // the SDK neither keeps nor reports a call's mute.
  std::unordered_set<LinphoneCall*> muted_calls;
  // The same for the speaker: these calls are not played here.
  std::unordered_set<LinphoneCall*> speaker_muted_calls;
  // Calls that have an output device of their own.
  std::unordered_set<LinphoneCall*> call_outputs;
  std::string default_root_ca;  // Restored by setTlsPolicy without a file.
  std::unordered_map<LinphoneCall*, std::string> recording_paths;
  std::unordered_map<LinphoneCall*, std::string> active_recordings;
  // The file of the last recording that was started, for takeEndedCalls.
  std::unordered_map<LinphoneCall*, std::string> started_recordings;
  std::string recording_directory;  // Empty: only explicit paths are armed.
  std::deque<FlValue*> ended_calls;  // Owned, oldest first.
  LinphonePtr<LinphoneConference, linphone_conference_unref> conference{
      nullptr, linphone_conference_unref};
  std::string conference_id;
  LocalConferenceSnapshot last_conference;
  std::string conference_recording;  // Path of the running mixed recording.
  GWeakRef events;

  explicit Session(FlEventChannel* channel) {
    g_autofree char* uuid = g_uuid_string_random();
    id_prefix = uuid;
    g_weak_ref_init(&events, G_OBJECT(channel));
  }

  ~Session() {
    listened = false;
    Stop();
    g_weak_ref_clear(&events);
  }

  Session(const Session&) = delete;
  Session& operator=(const Session&) = delete;

  void Emit(const char* kind, const char* state, const char* id_key = nullptr,
            const char* id = nullptr, LinphoneCall* call = nullptr,
            FlValue* snapshot = nullptr, const SipAccountEntry* account = nullptr) {
    if (!listened || state == nullptr) return;
    g_autoptr(GObject) event_object = G_OBJECT(g_weak_ref_get(&events));
    if (event_object == nullptr) return;
    g_autoptr(FlValue) event = fl_value_new_map();
    fl_value_set_string_take(event, "kind", fl_value_new_string(kind));
    fl_value_set_string_take(event, "state", fl_value_new_string(state));
    if (id_key != nullptr && id != nullptr) {
      fl_value_set_string_take(event, id_key, fl_value_new_string(id));
    }
    if (account) {
      fl_value_set_string_take(event, "accountId", fl_value_new_string(account->id.c_str()));
      SetResult(event, ReadSipResult(linphone_account_get_error_info(account->account)));
    }
    if (call) {
      AddAccountId(event, call);
      AddRemoteIdentity(event, call);
      AddDetails(event, ReadCallDetails(call));
      if (conference && linphone_call_get_conference(call) == conference.get()) {
        fl_value_set_string_take(event, "conferenceId", fl_value_new_string(conference_id.c_str()));
      }
    }
    if (snapshot) fl_value_set_string(event, "conference", snapshot);
    fl_event_channel_send(FL_EVENT_CHANNEL(event_object), event, nullptr, nullptr);
  }

  std::string NextId(const char* type) {
    return id_prefix + "-" + type + "-" + std::to_string(next_id++);
  }

  const std::string& CallId(LinphoneCall* call) {
    auto found = call_ids.find(call);
    if (found != call_ids.end()) return found->second;
    return call_ids.emplace(call, NextId("call")).first->second;
  }

  void EmitRegistration(const SipAccountEntry& account, LinphoneRegistrationState state) {
    Emit("registration", RegistrationName(state), nullptr, nullptr, nullptr, nullptr, &account);
  }

  // Null when the SDK matched no account.
  const std::string* AccountId(LinphoneCall* call) {
    auto found = call_accounts.find(call);
    if (found == call_accounts.end()) {
      const auto* params = linphone_call_get_params(call);
      auto* entry = params ? accounts.Find(linphone_call_params_get_account(params)) : nullptr;
      if (!entry) return nullptr;
      found = call_accounts.emplace(call, entry->id).first;
    }
    return &found->second;
  }

  void AddAccountId(FlValue* map, LinphoneCall* call) {
    if (const auto* id = AccountId(call)) {
      fl_value_set_string_take(map, "accountId", fl_value_new_string(id->c_str()));
    }
  }

  bool HasCall(std::string_view account_id) {
    for (auto* call : LiveCalls()) {
      const auto* id = AccountId(call);
      if (id && *id == account_id) return true;
    }
    return false;
  }

  std::vector<LinphoneCall*> LiveCalls() const {
    std::vector<LinphoneCall*> result;
    if (core == nullptr) return result;
    for (const auto* node = linphone_core_get_calls(core); node; node = bctbx_list_next(node)) {
      auto* call = static_cast<LinphoneCall*>(bctbx_list_get_data(node));
      if (call && IsLive(linphone_call_get_state(call)) && !dnd_calls.count(call)) {
        result.push_back(call);
      }
    }
    return result;
  }

  LinphoneCall* ActiveCall() const {
    if (core == nullptr) return nullptr;
    auto* current = linphone_core_get_current_call(core);
    if (current && IsLive(linphone_call_get_state(current)) && !dnd_calls.count(current)) {
      return current;
    }
    const auto calls = LiveCalls();
    return calls.empty() ? nullptr : calls.front();
  }

  LinphoneCall* RingingCall() const {
    for (auto* call : LiveCalls()) {
      if (IsRingingIncomingCall(linphone_call_get_state(call))) return call;
    }
    return nullptr;
  }

  LinphoneCall* FindCall(std::string_view id) {
    for (auto* call : LiveCalls()) {
      if (CallId(call) == id) return call;
    }
    return nullptr;
  }

  LinphoneCall* RequireCall(FlMethodCall* message, FlValue* args) {
    const char* id = StringArgument(args, "callId");
    if (id == nullptr) {
      Fail(message, "INVALID_ARGUMENT", "Provide a callId.");
      return nullptr;
    }
    auto* call = FindCall(id);
    if (!call) Fail(message, "NO_CALL", "This call does not belong to the active SIP session.");
    return call;
  }

  void SetRemoteAndAccount(FlValue* row, LinphoneCall* call) {
    fl_value_set_string_take(row, "id", fl_value_new_string(CallId(call).c_str()));
    fl_value_set_string_take(row, "direction",
                             fl_value_new_string(linphone_call_get_dir(call) == LinphoneCallIncoming
                                                     ? "incoming" : "outgoing"));
    AddRemoteIdentity(row, call);
    AddAccountId(row, call);
  }

  void SetCallMute(LinphoneCall* call, bool muted) {
    if (muted) muted_calls.insert(call);
    else muted_calls.erase(call);
    linphone_call_set_microphone_muted(call, muted ? TRUE : FALSE);
  }

  void SetCallSpeakerMute(LinphoneCall* call, bool muted) {
    if (muted) speaker_muted_calls.insert(call);
    else speaker_muted_calls.erase(call);
    linphone_call_set_speaker_muted(call, muted ? TRUE : FALSE);
  }

  bool IsSpeakerMuted(LinphoneCall* call) const {
    return speaker_muted_calls.count(call) || linphone_call_get_speaker_muted(call);
  }

  // The SDK also mutes a call itself, such as one that replaces a muted call.
  bool IsCallMuted(LinphoneCall* call) const {
    return muted_calls.count(call) || linphone_call_get_microphone_muted(call);
  }

  // Call once per call, when it reaches End or Error.
  void KeepEndedCall(LinphoneCall* call) {
    FlValue* row = fl_value_new_map();
    SetRemoteAndAccount(row, call);
    fl_value_set_string_take(row, "startedAtMs", fl_value_new_int(CallStartedAtMs(call)));
    fl_value_set_string_take(row, "durationMs", fl_value_new_int(CallDurationMs(call)));
    const auto details = ReadCallDetails(call);
    SetOptional(row, "outcome", details.outcome);
    SetResult(row, details.result);
    const auto recorded = started_recordings.find(call);
    if (recorded != started_recordings.end()) {
      fl_value_set_string_take(row, "recordFilePath", fl_value_new_string(recorded->second.c_str()));
    }
    ended_calls.push_back(row);
    if (ended_calls.size() > kMaxEndedCalls) {
      fl_value_unref(ended_calls.front());
      ended_calls.pop_front();
    }
  }

  void ClearEndedCalls() {
    for (auto* row : ended_calls) fl_value_unref(row);
    ended_calls.clear();
  }

  void TakeEndedCalls(FlMethodCall* message) {
    g_autoptr(FlValue) result = fl_value_new_list();
    for (auto* row : ended_calls) fl_value_append(result, row);
    ClearEndedCalls();
    fl_method_call_respond_success(message, result, nullptr);
  }

  void GetCalls(FlMethodCall* message) {
    g_autoptr(FlValue) result = fl_value_new_list();
    for (auto* call : LiveCalls()) {
      const char* state = CallName(linphone_call_get_state(call));
      if (state == nullptr) continue;
      g_autoptr(FlValue) row = fl_value_new_map();
      SetRemoteAndAccount(row, call);
      fl_value_set_string_take(row, "state", fl_value_new_string(state));
      AddDetails(row, ReadCallDetails(call));
      const auto armed = recording_paths.find(call);
      if (armed != recording_paths.end()) {
        fl_value_set_string_take(row, "recordFilePath", fl_value_new_string(armed->second.c_str()));
      }
      fl_value_set_string_take(row, "startedAtMs", fl_value_new_int(CallStartedAtMs(call)));
      fl_value_set_string_take(row, "durationMs", fl_value_new_int(CallDurationMs(call)));
      fl_value_set_string_take(row, "microphoneMuted",
                               fl_value_new_bool(IsCallMuted(call)));
      fl_value_set_string_take(row, "speakerMuted",
                               fl_value_new_bool(IsSpeakerMuted(call)));
      if (conference && linphone_call_get_conference(call) == conference.get()) {
        fl_value_set_string_take(row, "conferenceId", fl_value_new_string(conference_id.c_str()));
      }
      fl_value_append_take(result, g_steal_pointer(&row));
    }
    fl_method_call_respond_success(message, result, nullptr);
  }

  void SetDoNotDisturb(FlMethodCall* message, FlValue* args) {
    FlValue* value = Argument(args, "enabled");
    if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
      Fail(message, "INVALID_ARGUMENT", "Provide a boolean enabled value.");
      return;
    }
    do_not_disturb = fl_value_get_bool(value);
    if (core) ringtone.Apply(core, do_not_disturb);
    Success(message);
  }

  FlValue* ConferenceValue(const LocalConferenceSnapshot& snapshot) {
    FlValue* value = fl_value_new_map();
    const char* state = ConferenceName(snapshot.state);
    fl_value_set_string_take(value, "id", fl_value_new_string(conference_id.c_str()));
    fl_value_set_string_take(value, "state", fl_value_new_string(state ? state : "Unknown"));
    fl_value_set_string_take(value, "joined", fl_value_new_bool(snapshot.joined));
    fl_value_set_string_take(value, "microphoneMuted",
                             fl_value_new_bool(snapshot.microphone_muted));
    FlValue* calls = fl_value_new_list();
    for (auto* call : snapshot.calls) {
      fl_value_append_take(calls, fl_value_new_string(CallId(call).c_str()));
    }
    fl_value_set_string_take(value, "callIds", calls);
    FlValue* speaking = fl_value_new_list();
    for (auto* call : snapshot.speaking) {
      fl_value_append_take(speaking, fl_value_new_string(CallId(call).c_str()));
    }
    fl_value_set_string_take(value, "speakingCallIds", speaking);
    fl_value_set_string_take(value, "localSpeaking", fl_value_new_bool(snapshot.local_speaking));
    return value;
  }

  void GetConference(FlMethodCall* message) {
    PollConference();
    if (!conference) {
      Success(message);
      return;
    }
    auto snapshot = ReadLocalConference(core, conference.get());
    speakers.Apply(core, conference.get(), snapshot);
    g_autoptr(FlValue) value = ConferenceValue(snapshot);
    fl_method_call_respond_success(message, value, nullptr);
  }

  // Leaves out every value that the SDK has not measured.
  FlValue* LegValue(LinphoneCall* call) {
    const auto leg = ReadLegStatistics(call);
    FlValue* entry = fl_value_new_map();
    fl_value_set_string_take(entry, "callId", fl_value_new_string(CallId(call).c_str()));
    SetOptional(entry, "codec", leg.codec.c_str());
    SetOptional(entry, "clockRateHz", leg.clock_rate_hz);
    SetOptional(entry, "packetsSent", leg.packets_sent);
    SetOptional(entry, "packetsReceived", leg.packets_received);
    SetOptional(entry, "packetsLost", leg.packets_lost);
    SetOptional(entry, "packetsLate", leg.packets_late);
    SetOptional(entry, "lossPercent", leg.loss_percent);
    SetOptional(entry, "latePercent", leg.late_percent);
    SetOptional(entry, "remoteLossPercent", leg.remote_loss_percent);
    SetOptional(entry, "roundTripMs", leg.round_trip_ms);
    SetOptional(entry, "jitterBufferMs", leg.jitter_buffer_ms);
    SetOptional(entry, "receiveKbps", leg.receive_kbps);
    SetOptional(entry, "sendKbps", leg.send_kbps);
    SetOptional(entry, "receivedLevelDb", leg.received_level_db);
    SetOptional(entry, "sentLevelDb", leg.sent_level_db);
    SetOptional(entry, "quality", leg.quality);
    SetOptional(entry, "mediaEncryption", leg.media_encryption);
    return entry;
  }

  void GetCallStatistics(FlMethodCall* message, FlValue* args) {
    auto* call = RequireCall(message, args);
    if (!call) return;
    g_autoptr(FlValue) value = LegValue(call);
    fl_method_call_respond_success(message, value, nullptr);
  }

  void GetConferenceStatistics(FlMethodCall* message, FlValue* args) {
    const char* id = StringArgument(args, "conferenceId");
    if (!id || !conference || conference_id != id) {
      Fail(message, "NO_CONFERENCE", "This local conference is not active.");
      return;
    }
    const auto snapshot = ReadLocalConference(core, conference.get());
    g_autoptr(FlValue) value = fl_value_new_map();
    fl_value_set_string_take(value, "conferenceId", fl_value_new_string(conference_id.c_str()));
    fl_value_set_string_take(value, "joined", fl_value_new_bool(snapshot.joined));
    fl_value_set_string_take(value, "echoCancellationEnabled",
                             fl_value_new_bool(linphone_core_echo_cancellation_enabled(core)));
    SetOptional(value, "echoCancellerFilter", linphone_sdk_flutter::MixerEchoCanceller(core));
    SetOptional(value, "inputRoute",
                AudioRouteName(linphone_conference_get_input_audio_device(conference.get())));
    SetOptional(value, "outputRoute",
                AudioRouteName(linphone_conference_get_output_audio_device(conference.get())));
    FlValue* legs = fl_value_new_list();
    for (auto* call : snapshot.calls) {
      fl_value_append_take(legs, LegValue(call));
    }
    fl_value_set_string_take(value, "legs", legs);
    fl_method_call_respond_success(message, value, nullptr);
  }

  // Closes the mixed recording and reports the finished file once.
  bool FinishConferenceRecording() {
    if (conference_recording.empty()) return false;
    const std::string path = std::move(conference_recording);
    conference_recording.clear();
    StopConferenceRecorder(conference.get());
    const bool written = RecordingHasPayload(path.c_str());
    Emit("recording", written ? "Stopped" : "Failed", "conferenceId", conference_id.c_str());
    return written;
  }

  // Reports state, membership and joined changes. `event` names a failed
  // operation that leaves the native conference state as it is.
  void PollConference(bool force = false, const char* event = nullptr) {
    if (!conference) return;
    auto snapshot = ReadLocalConference(core, conference.get());
    const auto state = snapshot.state;
    if (state != LinphoneConferenceStateCreated) FinishConferenceRecording();
    MonitorAudio(snapshot);
    speakers.Apply(core, conference.get(), snapshot);
    if (force || event || !(snapshot == last_conference)) {
      g_autoptr(FlValue) value = ConferenceValue(snapshot);
      last_conference = std::move(snapshot);
      Emit("conference", event ? event : ConferenceName(state), "conferenceId",
           conference_id.c_str(), nullptr, value);
    }
    if (IsClosedConference(state)) {
      audio_monitor.End();
      conference.reset();
      conference_id.clear();
      last_conference = {};
      speakers.Clear();
    }
  }

  void MonitorAudio(const LocalConferenceSnapshot& snapshot, bool last = false) {
    const bool sample = audio_monitor.TakeSampleTurn() || last;
    for (auto* call : snapshot.calls) {
      audio_monitor.AddLeg(CallId(call));
      if (sample) audio_monitor.Sample(ReadLegStatistics(call));
    }
  }

  void GetConferenceAudioSummary(FlMethodCall* message) {
    PollConference();
    const auto& summary = audio_monitor.Read();
    if (!summary) {
      Success(message);
      return;
    }
    g_autoptr(FlValue) value = fl_value_new_map();
    SetOptional(value, "conferenceId", summary->conference_id.c_str());
    fl_value_set_string_take(value, "durationMs", fl_value_new_int(summary->duration_ms));
    fl_value_set_string_take(value, "legCount", fl_value_new_int(summary->leg_count));
    SetOptional(value, "worstLossPercent", summary->worst_loss_percent);
    SetOptional(value, "worstLatePercent", summary->worst_late_percent);
    SetOptional(value, "worstRemoteLossPercent", summary->worst_remote_loss_percent);
    SetOptional(value, "worstRoundTripMs", summary->worst_round_trip_ms);
    SetOptional(value, "worstJitterBufferMs", summary->worst_jitter_buffer_ms);
    SetOptional(value, "mixerCuts", summary->mixer_cuts);
    SetOptional(value, "mixerCutMs", summary->mixer_cut_ms);
    SetOptional(value, "jitterBufferResets", summary->jitter_buffer_resets);
    SetOptional(value, "worstTickerDelayMs", summary->worst_ticker_delay_ms);
    fl_method_call_respond_success(message, value, nullptr);
  }

  static Session* Get(LinphoneCore* core) {
    LinphoneCoreCbs* callbacks = linphone_core_get_current_callbacks(core);
    return callbacks == nullptr
               ? nullptr
               : static_cast<Session*>(linphone_core_cbs_get_user_data(callbacks));
  }

  static void OnRegistration(LinphoneCore* core, LinphoneAccount* changed,
                             LinphoneRegistrationState state, const char*) {
    Session* self = Get(core);
    SipAccountEntry* entry = self ? self->accounts.Find(changed) : nullptr;
    if (entry == nullptr) return;
    self->EmitRegistration(*entry, state);
    // Do not mutate the account list while inside a native SDK callback.
    if (entry->remove_at &&
        (state == LinphoneRegistrationCleared || state == LinphoneRegistrationFailed)) {
      entry->remove_at = g_get_monotonic_time();
      entry->last_event_due = false;
    }
  }

  static void OnCall(LinphoneCore* core, LinphoneCall* call, LinphoneCallState state,
                     const char*) {
    Session* self = Get(core);
    if (!self || !call) return;
    if (self->dnd_calls.count(call)) {
      if (state == LinphoneCallStateReleased) self->dnd_calls.erase(call);
      return;
    }
    if (state == LinphoneCallStatePushIncomingReceived && self->do_not_disturb &&
        !self->call_ids.count(call)) {
      return;
    }
    if (ShouldAutoDeclineIncomingCall(self->do_not_disturb,
                                      self->call_ids.count(call) != 0, state)) {
      // Mark before declining: the SDK may emit End synchronously.
      self->dnd_calls.insert(call);
      if (linphone_call_decline(call, LinphoneReasonBusy) == 0) return;
      self->dnd_calls.erase(call);
      self->playback.Stop();  // The call is visible after all.
    }
    // Use a copy because callback-driven cleanup can invalidate a map entry.
    const std::string id = self->CallId(call);
    // The new audio stream of a call that was muted without one starts open.
    if (IsLive(state) && self->muted_calls.count(call) && !linphone_call_get_conference(call) &&
        !linphone_call_get_microphone_muted(call)) {
      linphone_call_set_microphone_muted(call, TRUE);
    }
    if (IsLive(state) && self->speaker_muted_calls.count(call) &&
        !linphone_call_get_conference(call) && !linphone_call_get_speaker_muted(call)) {
      linphone_call_set_speaker_muted(call, TRUE);
    }
    // Before the event, so that the app can take it while it handles the event.
    // Released follows End or Error and adds nothing.
    if (state == LinphoneCallStateEnd || state == LinphoneCallStateError) self->KeepEndedCall(call);
    self->Emit("call", CallName(state), "callId", id.c_str(), call);
    if (!IsLive(state) || state == LinphoneCallStatePausedByRemote) {
      auto pending = self->active_recordings.find(call);
      if (pending != self->active_recordings.end()) {
        const std::string path = std::move(pending->second);
        self->active_recordings.erase(pending);
        if (IsRecording(call)) linphone_call_stop_recording(call);
        self->Emit("recording", RecordingHasPayload(path.c_str())
                                    ? "Stopped" : "Failed", "callId", id.c_str());
      }
      if (!IsLive(state)) {
        self->recording_paths.erase(call);
        self->started_recordings.erase(call);
      }
      if (state == LinphoneCallStateReleased) {
        self->call_ids.erase(call);
        self->call_accounts.erase(call);
        self->muted_calls.erase(call);
        self->speaker_muted_calls.erase(call);
        self->call_outputs.erase(call);
      }
    }
  }

  // The SDK rings before it reports the call state, so stop the playback here.
  static void OnCallCreated(LinphoneCore* core, LinphoneCall* call) {
    Session* self = Get(core);
    if (!self || (self->do_not_disturb && linphone_call_get_dir(call) == LinphoneCallIncoming)) {
      return;
    }
    self->playback.Stop();
  }

  static void OnTransfer(LinphoneCore* core, LinphoneCall* call, LinphoneCallState) {
    Session* self = Get(core);
    if (!self || self->dnd_calls.count(call) || !self->call_ids.count(call)) return;
    const std::string id = self->CallId(call);
    self->Emit("call", CallName(linphone_call_get_state(call)), "callId", id.c_str(), call);
  }

  // The SDK reports one switch several times, so Tick sends the events.
  static void OnAudioDevice(LinphoneCore* core, LinphoneAudioDevice*) {
    if (Session* self = Get(core)) self->audio_route_changed = true;
  }

  // Also reported while the Core starts, before the app can know any device.
  static void OnAudioDeviceList(LinphoneCore* core) {
    Session* self = Get(core);
    if (self && linphone_core_get_global_state(core) == LinphoneGlobalOn) {
      self->Emit("audioDevices", "Changed");
    }
  }

  void EmitCalls() {
    for (auto* call : LiveCalls()) {
      const std::string id = CallId(call);
      Emit("call", CallName(linphone_call_get_state(call)), "callId", id.c_str(), call);
    }
  }

  // One event per entry, at most a batch per turn.
  void SendLogs() {
    if (!listened) return;
    g_autoptr(GObject) event_object = G_OBJECT(g_weak_ref_get(&events));
    if (event_object == nullptr) return;
    for (const LogEntry& entry : logs.TakeLogs(200)) {
      g_autoptr(FlValue) event = fl_value_new_map();
      fl_value_set_string_take(event, "type", fl_value_new_string("log"));
      fl_value_set_string_take(event, "level", fl_value_new_string(LogLevelName(entry.level)));
      SetOptional(event, "domain", entry.domain.c_str());
      fl_value_set_string_take(event, "message", fl_value_new_string(entry.message.c_str()));
      fl_value_set_string_take(event, "timeMs", fl_value_new_int(entry.time_ms));
      fl_event_channel_send(FL_EVENT_CHANNEL(event_object), event, nullptr, nullptr);
    }
  }

  static gboolean Tick(gpointer data) {
    auto* self = static_cast<Session*>(data);
    if (self->replay) {
      self->replay = false;
      for (const auto& entry : self->accounts.entries) {
        self->EmitRegistration(entry, linphone_account_get_state(entry.account));
      }
      for (auto* call : self->LiveCalls()) {
        const auto& id = self->CallId(call);
        self->Emit("call", CallName(linphone_call_get_state(call)), "callId", id.c_str(), call);
        if (self->active_recordings.count(call)) {
          self->Emit("recording", "Started", "callId", id.c_str());
        }
      }
      self->PollConference(true);
      if (!self->conference_recording.empty()) {
        self->Emit("recording", "Started", "conferenceId", self->conference_id.c_str());
      }
    }
    linphone_core_iterate(self->core);
    self->playback.Poll();
    if (self->audio_route_changed) {
      self->audio_route_changed = false;
      self->EmitCalls();
    }
    self->PollConference();
    self->SendLogs();
    for (const auto& entry : self->accounts.entries) {
      if (entry.remove_at) entry.StopRegistering();
    }
    const gint64 now = g_get_monotonic_time();
    while (auto* entry = self->accounts.FindIf([now](const SipAccountEntry& account) {
             return account.remove_at && now >= *account.remove_at;
           })) {
      // The server did not answer in time.
      if (entry->last_event_due) self->EmitRegistration(*entry, LinphoneRegistrationFailed);
      self->accounts.Remove(self->core, entry->account);
    }
    return G_SOURCE_CONTINUE;
  }

  bool Start() {
    if (core != nullptr) return true;
    LinphoneFactory* factory = linphone_factory_get();
    // A config without a filename deliberately avoids writing SIP credentials.
    LinphonePtr<LinphoneConfig, linphone_config_unref> config(
        linphone_config_new_from_buffer(
            "[sip]\nverify_server_certs=1\nverify_server_cn=1\n"
            "[storage]\nuri=null\n[misc]\nconference_type=local\n"),
        linphone_config_unref);
    if (!config) return false;
    core = linphone_factory_create_core_with_config_3(factory, config.get(), nullptr);
    if (core == nullptr) return false;
    callbacks = linphone_factory_create_core_cbs(factory);
    if (callbacks == nullptr) {
      linphone_core_unref(core);
      core = nullptr;
      return false;
    }
    linphone_core_cbs_set_user_data(callbacks, this);
    linphone_core_cbs_set_account_registration_state_changed(callbacks, OnRegistration);
    linphone_core_cbs_set_call_state_changed(callbacks, OnCall);
    linphone_core_cbs_set_call_created(callbacks, OnCallCreated);
    linphone_core_cbs_set_transfer_state_changed(callbacks, OnTransfer);
    linphone_core_cbs_set_audio_device_changed(callbacks, OnAudioDevice);
    linphone_core_cbs_set_audio_devices_list_updated(callbacks, OnAudioDeviceList);
    linphone_core_add_callbacks(core, callbacks);
    linphone_core_set_max_calls(core, static_cast<int>(kMaxCalls));
    linphone_core_enable_video_capture(core, FALSE);
    linphone_core_enable_video_display(core, FALSE);
    linphone_core_enable_push_notification(core, FALSE);
    linphone_core_enable_native_ringing(core, FALSE);
    linphone_sdk_flutter::UseBasicJitterBuffer(core);
    // Use the system trust bundle when available; never disable verification.
    constexpr char kSystemCa[] = "/etc/ssl/certs/ca-certificates.crt";
    if (g_file_test(kSystemCa, G_FILE_TEST_IS_REGULAR)) {
      linphone_core_set_root_ca(core, kSystemCa);
    }
    const char* root_ca = linphone_core_get_root_ca(core);
    default_root_ca = root_ca ? root_ca : "";
    linphone_core_verify_server_certificates(core, TRUE);
    linphone_core_verify_server_cn(core, TRUE);
    linphone_sdk_flutter::UseStandaloneEchoCanceller(core);
    audio_monitor.Attach();
    logs.Attach();
    if (linphone_core_start(core) != 0) {
      Stop();
      return false;
    }
    ringtone.Attach(core);
    if (do_not_disturb) ringtone.Apply(core, true);
    // Flutter GTK delivers platform channel traffic on this same main context.
    // Liblinphone Core is not thread-safe; never iterate it on a worker thread.
    iterate = g_timeout_add(kIterateIntervalMs, Tick, this);
    return true;
  }

  bool CheckRuntime(FlMethodCall* call) {
    if (!HasStandaloneSdk()) {
      Fail(call, "SDK_RUNTIME_INVALID", "Use a standalone, non-JNI Liblinphone SDK.");
      return false;
    }
    const char* runtime_version = linphone_core_get_version();
    if (runtime_version == nullptr || std::string_view(runtime_version) != kSdkVersion) {
      Fail(call, "SDK_VERSION_MISMATCH", "The Linux plugin requires Liblinphone 5.5.49.");
      return false;
    }
    return true;
  }

  // Settings can come before an account, so they start the Core as well.
  bool StartFor(FlMethodCall* call) {
    if (core) return true;
    if (!CheckRuntime(call)) return false;
    if (Start()) return true;
    Fail(call, "SDK_ERROR", "Could not start Liblinphone.");
    return false;
  }

  void Stop() {
    if (iterate != 0) {
      g_source_remove(iterate);
      iterate = 0;
    }
    do_not_disturb = false;
    ringer_selected = false;
    audio_route_changed = false;
    ringtone.Clear();
    playback.Stop();
    recording_directory.clear();
    ClearEndedCalls();
    if (core == nullptr) {
      logs.Detach();
      return;
    }
    FinishConferenceRecording();
    if (callbacks != nullptr) {
      linphone_core_remove_callbacks(core, callbacks);
      linphone_core_cbs_unref(callbacks);
      callbacks = nullptr;
    }
    // Keep auth in the SDK until Stop so it can gracefully end SIP activity.
    if (linphone_core_get_global_state(core) == LinphoneGlobalOn) {
      linphone_core_stop(core);
    }
    accounts.Clear();
    conference.reset();
    conference_id.clear();
    last_conference = {};
    call_ids.clear();
    call_accounts.clear();
    dnd_calls.clear();
    muted_calls.clear();
    speaker_muted_calls.clear();
    call_outputs.clear();
    speakers.Clear();
    recording_paths.clear();
    active_recordings.clear();
    started_recordings.clear();
    // Calls that the stop itself ended are not for the next session.
    ClearEndedCalls();
    linphone_core_unref(core);
    core = nullptr;
    audio_monitor.Detach();
    logs.Detach();
    replay = false;
  }

  // register and addAccount. Only register answers without the account ID.
  void AddAccount(FlMethodCall* call, FlValue* args, bool from_register) {
    if (from_register && accounts.Registered() != nullptr) {
      Fail(call, "ACCOUNT_EXISTS",
           "Unregister the current SIP account and wait for it to clear first.");
      return;
    }
    if (from_register && ActiveCall() != nullptr) {
      Fail(call, "CALL_ACTIVE", "End the current call first.");
      return;
    }
    const char* identity_text = StringArgument(args, "identity");
    const char* registrar_text = StringArgument(args, "registrar");
    const char* username = StringArgument(args, "username");
    const char* password = StringArgument(args, "password");
    const char* transport_text = StringArgument(args, "transport");
    if (!IsSipUri(identity_text) || !IsSipUri(registrar_text) ||
        username == nullptr || password == nullptr || transport_text == nullptr) {
      Fail(call, "INVALID_ARGUMENT",
           "Provide SIP identity, registrar, username, password and transport.");
      return;
    }
    const std::string_view transport_name(transport_text);
    LinphoneTransportType transport;
    if (transport_name == "udp") transport = LinphoneTransportUdp;
    else if (transport_name == "tcp") transport = LinphoneTransportTcp;
    else if (transport_name == "tls") transport = LinphoneTransportTls;
    else {
      Fail(call, "INVALID_ARGUMENT", "Transport must be udp, tcp or tls.");
      return;
    }

    FlValue* name_value = Argument(args, "displayName");
    FlValue* expiry_value = Argument(args, "expirySeconds");
    if (Given(name_value) && fl_value_get_type(name_value) != FL_VALUE_TYPE_STRING) {
      Fail(call, "INVALID_ARGUMENT", "The display name must be a string.");
      return;
    }
    if (Given(expiry_value) && (fl_value_get_type(expiry_value) != FL_VALUE_TYPE_INT ||
                                fl_value_get_int(expiry_value) < 1 ||
                                fl_value_get_int(expiry_value) > G_MAXINT32)) {
      Fail(call, "INVALID_ARGUMENT", "The registration expiry must be at least one second.");
      return;
    }
    const char* proxy_text = StringArgument(args, "outboundProxy");
    if (Given(Argument(args, "outboundProxy")) && (!proxy_text || !IsProxyUri(proxy_text))) {
      Fail(call, "INVALID_ARGUMENT", "The outbound proxy must be a SIP or SIPS URI.");
      return;
    }
    const auto headers = HeadersArgument(args);
    if (!headers) {
      Fail(call, "INVALID_ARGUMENT", kBadHeaders);
      return;
    }

    if (!CheckRuntime(call)) return;

    LinphoneFactory* factory = linphone_factory_get();
    LinphonePtr<LinphoneAddress, linphone_address_unref> identity(
        linphone_factory_create_address(factory, identity_text), linphone_address_unref);
    LinphonePtr<LinphoneAddress, linphone_address_unref> registrar(
        linphone_factory_create_address(factory, registrar_text), linphone_address_unref);
    const char* identity_user =
        identity ? linphone_address_get_username(identity.get()) : nullptr;
    if (!identity || !registrar || identity_user == nullptr || identity_user[0] == '\0' ||
        (transport != LinphoneTransportTls &&
         (linphone_address_get_secure(identity.get()) ||
          linphone_address_get_secure(registrar.get()))) ||
        linphone_address_set_transport(registrar.get(), transport) != 0) {
      Fail(call, "INVALID_ARGUMENT", "Invalid SIP address or incompatible transport.");
      return;
    }
    LinphonePtr<LinphoneAddress, linphone_address_unref> proxy(
        proxy_text ? linphone_factory_create_address(factory, proxy_text) : nullptr,
        linphone_address_unref);
    // The account's transport applies unless the proxy names its own, so that
    // a TLS account does not send its REGISTER over UDP.
    if (proxy_text &&
        (!proxy || (!linphone_address_get_secure(proxy.get()) &&
                    linphone_sdk_flutter::FindIgnoreCase(proxy_text, ";transport=") ==
                        std::string_view::npos &&
                    linphone_address_set_transport(proxy.get(), transport) != 0) ||
         (transport != LinphoneTransportTls && linphone_address_get_secure(proxy.get())) ||
         (transport == LinphoneTransportTls && !linphone_address_get_secure(proxy.get()) &&
          linphone_address_get_transport(proxy.get()) != LinphoneTransportTls))) {
      Fail(call, "INVALID_ARGUMENT", "The SDK rejected the outbound proxy.");
      return;
    }
    if (const auto* existing = accounts.Find(identity.get())) {
      if (existing->remove_at) {
        Fail(call, "UNREGISTER_PENDING", "The previous account is still unregistering.");
      } else {
        Fail(call, "ACCOUNT_EXISTS", "This SIP identity has an account already.");
      }
      return;
    }
    if (!StartFor(call)) return;
    // The SDK quotes and escapes it.
    if (const char* name = StringArgument(args, "displayName")) {
      linphone_address_set_display_name(identity.get(), name);
    }
    LinphonePtr<LinphoneAccountParams, linphone_account_params_unref> params(
        linphone_core_create_account_params(core), linphone_account_params_unref);
    if (!params ||
        linphone_account_params_set_identity_address(params.get(), identity.get()) != 0 ||
        linphone_account_params_set_server_address(params.get(), registrar.get()) != 0) {
      Fail(call, "INVALID_ARGUMENT", "The SDK rejected the SIP account addresses.");
      return;
    }
    if (Given(expiry_value)) {
      linphone_account_params_set_expires(params.get(),
                                          static_cast<int>(fl_value_get_int(expiry_value)));
    }
    linphone_account_params_set_push_notification_allowed(params.get(), FALSE);
    linphone_account_params_set_remote_push_notification_allowed(params.get(), FALSE);
    linphone_account_params_enable_register(params.get(), TRUE);
    const std::string id = NextId("account");
    if (!accounts.Add(core, params.get(), identity.get(), username, password, id, from_register,
                      AccountRouting{proxy.get(), *headers})) {
      Fail(call, "SDK_ERROR", "The SDK could not add the SIP account.");
      return;
    }
    if (from_register) {
      Success(call);
      return;
    }
    g_autoptr(FlValue) result = fl_value_new_string(id.c_str());
    fl_method_call_respond_success(call, result, nullptr);
  }

  // Removes the account at once, or starts to unregister it. removeAccount asks
  // for a last event. Returns false after it has answered with an error.
  bool Retire(FlMethodCall* call, SipAccountEntry& entry, bool last_event) {
    if (entry.remove_at) return true;
    const auto current = linphone_account_get_state(entry.account);
    if (current == LinphoneRegistrationNone || current == LinphoneRegistrationCleared ||
        current == LinphoneRegistrationFailed) {
      if (last_event) {
        EmitRegistration(entry, current == LinphoneRegistrationCleared
                                    ? current : LinphoneRegistrationNone);
      }
      accounts.Remove(core, entry.account);
      return true;
    }
    entry.remove_at = g_get_monotonic_time() + kUnregisterTimeoutUs;
    entry.last_event_due = last_event;
    // With a REGISTER unanswered, Tick does this after the answer.
    if (!entry.StopRegistering()) {
      entry.remove_at.reset();
      Fail(call, "SDK_ERROR", "The SDK did not accept the unregister request.");
      return false;
    }
    return true;
  }

  void Unregister(FlMethodCall* call) {
    auto* entry = accounts.Registered();
    // Calls of the other accounts stay.
    for (auto* live : LiveCalls()) {
      const auto* id = AccountId(live);
      if (!id || (entry && *id == entry->id)) {
        Fail(call, "CALL_ACTIVE", "End the current call first.");
        return;
      }
    }
    if (entry == nullptr || Retire(call, *entry, false)) Success(call);
  }

  // The account named by the accountId argument. Answers with an error.
  SipAccountEntry* RequireAccount(FlMethodCall* call, FlValue* args) {
    const char* id = StringArgument(args, "accountId");
    if (id == nullptr) {
      Fail(call, "INVALID_ARGUMENT", "Provide an accountId.");
      return nullptr;
    }
    auto* entry = accounts.Find(std::string_view(id));
    if (entry == nullptr) Fail(call, "NOT_FOUND", "This SIP account does not exist.");
    return entry;
  }

  static bool Given(FlValue* value) {
    return value && fl_value_get_type(value) != FL_VALUE_TYPE_NULL;
  }

  void RemoveAccount(FlMethodCall* call, FlValue* args) {
    auto* entry = RequireAccount(call, args);
    if (entry == nullptr) return;
    if (entry->remove_at) {
      Success(call);
      return;
    }
    if (HasCall(entry->id)) {
      Fail(call, "ACCOUNT_IN_USE", "End the calls of this account first.");
      return;
    }
    if (Retire(call, *entry, true)) Success(call);
  }

  void GetAccounts(FlMethodCall* message) {
    g_autoptr(FlValue) result = fl_value_new_list();
    for (const auto& entry : accounts.entries) {
      const char* state = RegistrationName(linphone_account_get_state(entry.account));
      FlValue* row = fl_value_new_map();
      fl_value_set_string_take(row, "id", fl_value_new_string(entry.id.c_str()));
      fl_value_set_string_take(row, "identity", fl_value_new_string(entry.identity_uri().c_str()));
      fl_value_set_string_take(row, "state", fl_value_new_string(state ? state : "None"));
      SetResult(row, ReadSipResult(linphone_account_get_error_info(entry.account)));
      fl_value_append_take(result, row);
    }
    fl_method_call_respond_success(message, result, nullptr);
  }

  // Without an accountId, every account.
  void RefreshRegistration(FlMethodCall* message, FlValue* args) {
    const SipAccountEntry* only = nullptr;
    if (Given(Argument(args, "accountId"))) {
      only = RequireAccount(message, args);
      if (only == nullptr) return;
    }
    bool refreshed = false;
    for (const auto& entry : accounts.entries) {
      if (entry.remove_at || (only && only != &entry)) continue;
      linphone_account_refresh_register(entry.account);
      refreshed = true;
    }
    if (!refreshed) {
      Fail(message, "NOT_REGISTERED", "Register a SIP account first.");
      return;
    }
    Success(message);
  }

  void GetAudioCodecs(FlMethodCall* message) {
    if (!StartFor(message)) return;
    g_autoptr(FlValue) result = fl_value_new_list();
    for (const auto& codec : linphone_sdk_flutter::ReadAudioCodecs(core)) {
      FlValue* row = fl_value_new_map();
      fl_value_set_string_take(row, "id", fl_value_new_string(codec.id.c_str()));
      fl_value_set_string_take(row, "name", fl_value_new_string(codec.name.c_str()));
      fl_value_set_string_take(row, "clockRateHz", fl_value_new_int(codec.clock_rate_hz));
      fl_value_set_string_take(row, "channels", fl_value_new_int(codec.channels));
      fl_value_set_string_take(row, "enabled", fl_value_new_bool(codec.enabled));
      fl_value_append_take(result, row);
    }
    fl_method_call_respond_success(message, result, nullptr);
  }

  void SetAudioCodecs(FlMethodCall* message, FlValue* args) {
    FlValue* ids = Argument(args, "codecIds");
    std::vector<std::string> selected;
    if (ids && fl_value_get_type(ids) == FL_VALUE_TYPE_LIST) {
      for (size_t i = 0; i < fl_value_get_length(ids); ++i) {
        auto* id = fl_value_get_list_value(ids, i);
        // An empty name never matches a codec.
        selected.emplace_back(fl_value_get_type(id) == FL_VALUE_TYPE_STRING
                                  ? fl_value_get_string(id) : "");
      }
    }
    if (!selected.empty() && !StartFor(message)) return;
    if (selected.empty() || !linphone_sdk_flutter::SelectAudioCodecs(core, selected)) {
      Fail(message, "INVALID_ARGUMENT", "Choose distinct codec IDs from getAudioCodecs.");
      return;
    }
    Success(message);
  }

  static std::optional<TurnServer> TurnArgument(FlValue* args) {
    const char* host = StringArgument(args, "turnHost");
    const char* username = StringArgument(args, "turnUsername");
    const char* password = StringArgument(args, "turnPassword");
    const char* transport = StringArgument(args, "turnTransport");
    FlValue* port = Argument(args, "turnPort");
    if (!host || !IsTurnHost(host) || !username || !IsOneLine(username) || !password || !transport ||
        !port || fl_value_get_type(port) != FL_VALUE_TYPE_INT || fl_value_get_int(port) < 1 ||
        fl_value_get_int(port) > 65535) {
      return std::nullopt;
    }
    const std::string_view name(transport);
    if (name != "udp" && name != "tcp" && name != "tls") return std::nullopt;
    return TurnServer{host, static_cast<int>(fl_value_get_int(port)), username, password, transport};
  }

  void SetNatPolicy(FlMethodCall* message, FlValue* args) {
    FlValue* ice = Argument(args, "iceEnabled");
    FlValue* server = Argument(args, "stunServer");
    const char* stun = StringArgument(args, "stunServer");
    if (!ice || fl_value_get_type(ice) != FL_VALUE_TYPE_BOOL ||
        (server && fl_value_get_type(server) != FL_VALUE_TYPE_NULL && !stun)) {
      Fail(message, "INVALID_ARGUMENT", "Provide iceEnabled and an optional STUN server.");
      return;
    }
    const bool relayed = Given(Argument(args, "turnHost")) || Given(Argument(args, "turnPort")) ||
                         Given(Argument(args, "turnUsername")) ||
                         Given(Argument(args, "turnPassword")) ||
                         Given(Argument(args, "turnTransport"));
    std::optional<TurnServer> turn;
    if (relayed) {
      turn = TurnArgument(args);
      if (!turn || !fl_value_get_bool(ice) || Given(Argument(args, "stunServer"))) {
        Fail(message, "INVALID_ARGUMENT",
             "A TURN server needs ICE, a host, a port, a login and a transport, "
             "and replaces the STUN server.");
        return;
      }
    }
    if (!StartFor(message)) return;
    if (!linphone_sdk_flutter::SetNatPolicy(core, stun, fl_value_get_bool(ice),
                                            turn ? &*turn : nullptr)) {
      Fail(message, "SDK_ERROR", "Could not prepare the NAT policy.");
      return;
    }
    Success(message);
  }

  void SetMicrophoneGain(FlMethodCall* message, FlValue* args) {
    FlValue* value = Argument(args, "decibels");
    if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_FLOAT ||
        !std::isfinite(static_cast<float>(fl_value_get_float(value)))) {
      Fail(message, "INVALID_ARGUMENT", "Provide a finite gain in decibels.");
      return;
    }
    if (!StartFor(message)) return;
    linphone_sdk_flutter::SetMicrophoneGain(core, conference.get(),
                                            static_cast<float>(fl_value_get_float(value)));
    Success(message);
  }

  void SetSpeakerGain(FlMethodCall* message, FlValue* args) {
    FlValue* value = Argument(args, "decibels");
    if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_FLOAT ||
        !std::isfinite(static_cast<float>(fl_value_get_float(value)))) {
      Fail(message, "INVALID_ARGUMENT", "Provide a finite gain in decibels.");
      return;
    }
    if (!StartFor(message)) return;
    linphone_sdk_flutter::SetSpeakerGain(core, conference.get(),
                                         static_cast<float>(fl_value_get_float(value)));
    Success(message);
  }

  void SetLogLevel(FlMethodCall* message, FlValue* args) {
    std::optional<linphone_sdk_flutter::LogLevel> level;
    if (Given(Argument(args, "level"))) {
      const char* name = StringArgument(args, "level");
      if (name) level = linphone_sdk_flutter::ParseLogLevel(name);
      if (!level) {
        Fail(message, "INVALID_ARGUMENT", "The level must be error, warning, info or debug.");
        return;
      }
    }
    // Before the Core starts this also covers its start.
    if (level) logs.Attach();
    logs.SetLevel(level);
    Success(message);
  }

  void SetMediaEncryption(FlMethodCall* message, FlValue* args) {
    const char* name = StringArgument(args, "encryption");
    FlValue* mandatory = Argument(args, "mandatory");
    const std::string_view encryption(name ? name : "");
    LinphoneMediaEncryption value = LinphoneMediaEncryptionNone;
    if (encryption == "srtp") value = LinphoneMediaEncryptionSRTP;
    else if (encryption == "dtlsSrtp") value = LinphoneMediaEncryptionDTLS;
    const bool known = value != LinphoneMediaEncryptionNone || encryption == "none";
    if (!known || !mandatory || fl_value_get_type(mandatory) != FL_VALUE_TYPE_BOOL ||
        (value == LinphoneMediaEncryptionNone && fl_value_get_bool(mandatory))) {
      Fail(message, "INVALID_ARGUMENT",
           "Choose none, srtp or dtlsSrtp; only an encryption can be mandatory.");
      return;
    }
    if (!StartFor(message)) return;
    if ((value == LinphoneMediaEncryptionDTLS && !PrepareCertificates()) ||
        !linphone_sdk_flutter::SetMediaEncryption(core, value, fl_value_get_bool(mandatory))) {
      Fail(message, "UNSUPPORTED", "This SDK does not support that media encryption.");
      return;
    }
    Success(message);
  }

  // The SDK keeps the DTLS certificate and its key in a directory, and turns
  // DTLS off without a word when that directory is missing, as on a computer
  // that never had Linphone.
  bool PrepareCertificates() {
    const char* current = linphone_core_get_user_certificates_path(core);
    if (current && g_file_test(current, G_FILE_TEST_IS_DIR)) return true;
    g_autofree char* own =
        g_build_filename(g_get_user_data_dir(), "linphone_sdk_flutter", "certificates", nullptr);
    if (g_mkdir_with_parents(own, 0700) != 0) return false;
    linphone_core_set_user_certificates_path(core, own);
    return true;
  }

  void SetDtmfMode(FlMethodCall* message, FlValue* args) {
    const char* mode = StringArgument(args, "mode");
    const std::string_view name(mode ? mode : "");
    if (name != "rfc4733" && name != "sipInfo") {
      Fail(message, "INVALID_ARGUMENT", "The mode must be rfc4733 or sipInfo.");
      return;
    }
    if (!StartFor(message)) return;
    linphone_sdk_flutter::SetDtmfInfo(core, name == "sipInfo");
    Success(message);
  }

  void SetAudioProcessing(FlMethodCall* message, FlValue* args) {
    std::optional<bool> values[3];
    const char* const keys[3] = {"echoCancellation", "noiseSuppression", "automaticGain"};
    bool any = false;
    for (int i = 0; i < 3; ++i) {
      FlValue* value = Argument(args, keys[i]);
      if (!Given(value)) continue;
      if (fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
        Fail(message, "INVALID_ARGUMENT", "The audio processing settings are booleans.");
        return;
      }
      values[i] = fl_value_get_bool(value);
      any = true;
    }
    if (!any) {
      Fail(message, "INVALID_ARGUMENT", "Choose at least one audio processing setting.");
      return;
    }
    if (!StartFor(message)) return;
    if (!linphone_sdk_flutter::SetAudioProcessing(core, values[0], values[1], values[2])) {
      Fail(message, "UNSUPPORTED", "This SDK has no noise suppression filter.");
      return;
    }
    Success(message);
  }

  void SetTlsPolicy(FlMethodCall* message, FlValue* args) {
    const char* path = StringArgument(args, "rootCertificatesPath");
    FlValue* verify = Argument(args, "verifyServer");
    if (!verify || fl_value_get_type(verify) != FL_VALUE_TYPE_BOOL ||
        (Given(Argument(args, "rootCertificatesPath")) &&
         (!path || !g_path_is_absolute(path) || !g_file_test(path, G_FILE_TEST_IS_REGULAR) ||
          access(path, R_OK) != 0))) {
      Fail(message, "INVALID_ARGUMENT",
           "Provide verifyServer and, optionally, an absolute path to a PEM file.");
      return;
    }
    if (!StartFor(message)) return;
    linphone_sdk_flutter::SetTlsPolicy(core, path ? path : default_root_ca,
                                       fl_value_get_bool(verify));
    Success(message);
  }

  void SetCallSpeakerMuted(FlMethodCall* message, FlValue* args) {
    auto* call = RequireCall(message, args);
    if (!call) return;
    FlValue* muted = Argument(args, "muted");
    if (!muted || fl_value_get_type(muted) != FL_VALUE_TYPE_BOOL) {
      Fail(message, "INVALID_ARGUMENT", "Provide a boolean muted value.");
      return;
    }
    if (linphone_call_get_conference(call)) {
      Fail(message, "INVALID_CALL_STATE", "A conference leg cannot be silenced on its own.");
      return;
    }
    SetCallSpeakerMute(call, fl_value_get_bool(muted));
    Success(message);
  }

  // A header of the last SIP message of the other side, such as its INVITE or
  // answer. Answers null when it is not there.
  void GetCallHeader(FlMethodCall* message, FlValue* args) {
    auto* call = RequireCall(message, args);
    if (!call) return;
    const char* name = StringArgument(args, "name");
    if (!name || !IsHeaderName(name)) {
      Fail(message, "INVALID_ARGUMENT", "Provide a header name.");
      return;
    }
    const auto* params = linphone_call_get_remote_params(call);
    const char* value = params ? linphone_call_params_get_custom_header(params, name) : nullptr;
    g_autoptr(FlValue) result =
        value ? fl_value_new_string(CleanUtf8(value).c_str()) : fl_value_new_null();
    fl_method_call_respond_success(message, result, nullptr);
  }

  void SetRingtone(FlMethodCall* message, FlValue* args) {
    FlValue* value = Argument(args, "filePath");
    const char* path = StringArgument(args, "filePath");
    if (value && fl_value_get_type(value) != FL_VALUE_TYPE_NULL && !PlayableWavRate(path)) {
      Fail(message, "INVALID_RINGTONE", "Use an absolute path to a 16-bit PCM .wav file.");
      return;
    }
    if (!StartFor(message)) return;
    ringtone.Select(path ? path : "");
    ringtone.Apply(core, do_not_disturb);
    Success(message);
  }

  void SetRingerDevice(FlMethodCall* message, FlValue* args) {
    const char* id = StringArgument(args, "deviceId");
    if (!id) {
      Fail(message, "INVALID_ARGUMENT", "Provide a deviceId.");
      return;
    }
    if (!StartFor(message)) return;
    if (!linphone_sdk_flutter::SetRingerDevice(core, id)) {
      Fail(message, "AUDIO_DEVICE_UNAVAILABLE", "The selected audio device is unavailable.");
      return;
    }
    ringer_selected = true;
    Success(message);
  }

  void SetUserAgent(FlMethodCall* message, FlValue* args) {
    const char* name = StringArgument(args, "name");
    const char* version = StringArgument(args, "version");
    if (!name || !version || !IsUserAgentToken(name) || !IsUserAgentToken(version)) {
      Fail(message, "INVALID_ARGUMENT", "Provide a name and a version without spaces.");
      return;
    }
    if (!StartFor(message)) return;
    linphone_core_set_user_agent(core, name, version);
    Success(message);
  }

  void SetRecordingDirectory(FlMethodCall* message, FlValue* args) {
    const char* path = StringArgument(args, "directoryPath");
    if (Given(Argument(args, "directoryPath")) && !IsRecordingDirectory(path)) {
      Fail(message, "INVALID_RECORDING_PATH", "Use an absolute path to a writable directory.");
      return;
    }
    recording_directory = path ? path : "";
    Success(message);
  }

  // A new file name in the recording directory. Empty when there is none or it
  // is not usable now: a call never fails because of recording.
  std::string NewRecordingPath() const {
    if (!IsRecordingDirectory(recording_directory.c_str())) return {};
    g_autofree char* uuid = g_uuid_string_random();
    const std::string name = std::string("call-") + uuid + ".wav";
    g_autofree char* path = g_build_filename(recording_directory.c_str(), name.c_str(), nullptr);
    return IsRecordPath(path) ? std::string(path) : std::string();
  }

  void SetIncomingCallTimeout(FlMethodCall* message, FlValue* args) {
    FlValue* value = Argument(args, "seconds");
    if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_INT || fl_value_get_int(value) < 1 ||
        fl_value_get_int(value) > G_MAXINT32) {
      Fail(message, "INVALID_ARGUMENT", "Provide a timeout of at least one second.");
      return;
    }
    if (!StartFor(message)) return;
    linphone_core_set_inc_timeout(core, static_cast<int>(fl_value_get_int(value)));
    Success(message);
  }

  void SetCallMicrophoneMuted(FlMethodCall* message, FlValue* args) {
    auto* call = RequireCall(message, args);
    if (!call) return;
    FlValue* muted = Argument(args, "muted");
    if (!muted || fl_value_get_type(muted) != FL_VALUE_TYPE_BOOL) {
      Fail(message, "INVALID_ARGUMENT", "Provide a boolean muted value.");
      return;
    }
    if (linphone_call_get_conference(call)) {
      Fail(message, "INVALID_CALL_STATE",
           "Mute a conference with setConferenceMicrophoneMuted.");
      return;
    }
    SetCallMute(call, fl_value_get_bool(muted));
    Success(message);
  }

  void StartPlayback(FlMethodCall* message, FlValue* args) {
    FlValue* start = Argument(args, "startMs");
    FlValue* end = Argument(args, "endMs");
    const auto given = [](FlValue* value) {
      return value && fl_value_get_type(value) != FL_VALUE_TYPE_NULL;
    };
    const auto milliseconds = [](FlValue* value) {
      return fl_value_get_type(value) == FL_VALUE_TYPE_INT ? fl_value_get_int(value) : -1;
    };
    const int64_t start_ms = given(start) ? milliseconds(start) : 0;
    std::optional<int64_t> end_ms;
    if (given(end)) end_ms = milliseconds(end);
    if (start_ms < 0 || (end_ms && *end_ms <= start_ms)) {
      Fail(message, "INVALID_ARGUMENT", "The start must not be negative or after the end.");
      return;
    }
    const char* path = StringArgument(args, "filePath");
    const auto rate = PlayableWavRate(path);
    if (!rate) {
      Fail(message, "PLAYBACK_FILE_ERROR", "Use an absolute path to a 16-bit PCM .wav file.");
      return;
    }
    if (ActiveCall()) {
      Fail(message, "CALL_ACTIVE", "End the current call first.");
      return;
    }
    if (!StartFor(message)) return;
    switch (playback.Start(core, path, *rate, start_ms, end_ms)) {
      case FilePlayback::Result::kStarted:
        Success(message);
        return;
      case FilePlayback::Result::kInvalidRange:
        Fail(message, "INVALID_ARGUMENT", "The start is after the end of the file.");
        return;
      case FilePlayback::Result::kFailed:
        Fail(message, "PLAYBACK_FILE_ERROR", "The SDK could not play this file.");
        return;
    }
  }

  void Dial(FlMethodCall* call, FlValue* args, bool multiple = false) {
    const char* uri = StringArgument(args, "uri");
    if (!IsSipUri(uri)) {
      Fail(call, "INVALID_ARGUMENT", "Destination must be a SIP or SIPS URI.");
      return;
    }
    if (!multiple && ActiveCall() != nullptr) {
      Fail(call, "CALL_ACTIVE", "End the current call first.");
      return;
    }
    if (multiple && LiveCalls().size() >= kMaxCalls) {
      Fail(call, "CALL_LIMIT", "End a call before opening another call.");
      return;
    }
    const auto headers = HeadersArgument(args);
    if (!headers) {
      Fail(call, "INVALID_ARGUMENT", kBadHeaders);
      return;
    }
    const char* record = OptionalRecordingPath(call, args);
    if (Argument(args, "recordFilePath") != nullptr && record == nullptr) return;
    const SipAccountEntry* account = nullptr;
    if (Given(Argument(args, "accountId"))) {
      account = RequireAccount(call, args);
      if (account == nullptr) return;
    } else {
      bool several = false;
      account = accounts.Only(&several);
      if (several) {
        Fail(call, "ACCOUNT_REQUIRED", "Choose the account to call from.");
        return;
      }
    }
    if (account == nullptr || account->remove_at ||
        linphone_account_get_state(account->account) != LinphoneRegistrationOk) {
      Fail(call, "NOT_REGISTERED", "SIP registration must succeed before calling.");
      return;
    }
    LinphonePtr<LinphoneAddress, linphone_address_unref> address(
        linphone_factory_create_address(linphone_factory_get(), uri),
        linphone_address_unref);
    if (!address) {
      Fail(call, "INVALID_ARGUMENT", "The SDK could not parse the SIP destination.");
      return;
    }
    LinphonePtr<LinphoneCallParams, linphone_call_params_unref> params(
        linphone_core_create_call_params(core, nullptr), linphone_call_params_unref);
    if (!params) {
      Fail(call, "SDK_ERROR", "Could not prepare audio call settings.");
      return;
    }
    linphone_call_params_set_account(params.get(), account->account);
    linphone_call_params_enable_audio(params.get(), TRUE);
    linphone_call_params_enable_video(params.get(), FALSE);
    for (const auto& [name, value] : *headers) {
      linphone_call_params_add_custom_header(params.get(), name.c_str(), value.c_str());
    }
    const std::string armed = record ? record : NewRecordingPath();
    if (!armed.empty()) linphone_call_params_set_record_file(params.get(), armed.c_str());
    LinphoneCall* outgoing = linphone_core_invite_address_with_params(core, address.get(), params.get());
    if (!outgoing) {
      Fail(call, "SDK_ERROR", "The SDK could not start this call.");
      return;
    }
    if (!IsLive(linphone_call_get_state(outgoing))) {
      Fail(call, "SDK_ERROR", "The outgoing call ended before it was established.");
      return;
    }
    const auto& id = CallId(outgoing);
    if (!armed.empty()) recording_paths[outgoing] = armed;
    if (multiple) {
      g_autoptr(FlValue) result = fl_value_new_string(id.c_str());
      fl_method_call_respond_success(call, result, nullptr);
    } else {
      Success(call);
    }
  }

  const char* OptionalRecordingPath(FlMethodCall* call, FlValue* args) {
    if (Argument(args, "recordFilePath") == nullptr) return nullptr;
    const char* record = StringArgument(args, "recordFilePath");
    if (!IsRecordPath(record)) {
      Fail(call, "INVALID_RECORDING_PATH",
           "Use a new absolute .wav path in a writable directory.");
      return nullptr;
    }
    return record;
  }

  void Answer(FlMethodCall* call, FlValue* args = nullptr, bool targeted = false) {
    LinphoneCall* ringing = targeted ? RequireCall(call, args) : RingingCall();
    if (targeted && !ringing) return;
    if (ringing == nullptr ||
        !IsRingingIncomingCall(linphone_call_get_state(ringing))) {
      Fail(call, "CALL_NOT_RINGING", "There is no ringing call to answer.");
      return;
    }
    LinphonePtr<LinphoneCallParams, linphone_call_params_unref> params(
        linphone_core_create_call_params(core, ringing), linphone_call_params_unref);
    if (!params) {
      Fail(call, "SDK_ERROR", "Could not prepare audio call settings.");
      return;
    }
    linphone_call_params_enable_audio(params.get(), TRUE);
    linphone_call_params_enable_video(params.get(), FALSE);
    // Muted while it rang: answering must not open the microphone.
    if (muted_calls.count(ringing)) linphone_call_params_enable_mic(params.get(), FALSE);
    const char* record = OptionalRecordingPath(call, args);
    if (Argument(args, "recordFilePath") != nullptr && record == nullptr) return;
    LinphonePtr<LinphoneCall, linphone_call_unref> keep(ringing ? linphone_call_ref(ringing) : nullptr,
                                                      linphone_call_unref);
    const std::string armed = record ? record : NewRecordingPath();
    if (!armed.empty()) linphone_call_params_set_record_file(params.get(), armed.c_str());
    if (linphone_call_accept_with_params(ringing, params.get()) != 0) {
      Fail(call, "SDK_ERROR", "The SDK could not answer this call.");
      return;
    }
    if (!armed.empty() && IsLive(linphone_call_get_state(ringing))) recording_paths[ringing] = armed;
    if (ringer_selected && !call_outputs.count(ringing) &&
        IsLive(linphone_call_get_state(ringing))) {
      linphone_sdk_flutter::UseDefaultOutputDevice(core, ringing);
    }
    Success(call);
  }

  void OperateCall(FlMethodCall* message, FlValue* args, std::string_view method) {
    auto* call = RequireCall(message, args);
    if (!call) return;
    const auto state = linphone_call_get_state(call);
    int rc = -1;
    if (method == "rejectCall") {
      if (!IsRingingIncomingCall(state)) {
        Fail(message, "CALL_NOT_RINGING", "Only a ringing call can be rejected.");
        return;
      }
      const char* reason = Argument(args, "reason") ? StringArgument(args, "reason") : "declined";
      const bool busy = reason && std::string_view(reason) == "busy";
      if (!busy && (!reason || std::string_view(reason) != "declined")) {
        Fail(message, "INVALID_ARGUMENT", "The reason must be declined or busy.");
        return;
      }
      rc = linphone_call_decline(call, busy ? LinphoneReasonBusy : LinphoneReasonDeclined);
    } else if (method == "hangUpCall") {
      rc = linphone_call_terminate(call);
    } else if (method == "holdCall" || method == "resumeCall") {
      const bool hold = method == "holdCall";
      if (active_recordings.count(call)) {
        Fail(message, "RECORDING_ACTIVE", "Stop recording before changing hold state.");
        return;
      }
      if (linphone_call_get_conference(call) ||
          (hold ? state != LinphoneCallStateStreamsRunning : state != LinphoneCallStatePaused)) {
        Fail(message, "INVALID_CALL_STATE", "The call cannot change hold state now.");
        return;
      }
      rc = hold ? linphone_call_pause(call) : linphone_call_resume(call);
    } else if (method == "sendDtmf") {
      const char* tone = StringArgument(args, "tone");
      constexpr std::string_view valid = "0123456789*#ABCD";
      if (!tone || tone[1] != '\0' || valid.find(tone[0]) == std::string_view::npos) {
        Fail(message, "INVALID_ARGUMENT", "Provide one DTMF tone.");
        return;
      }
      if (state != LinphoneCallStateStreamsRunning) {
        Fail(message, "INVALID_CALL_STATE", "DTMF requires a running call.");
        return;
      }
      rc = linphone_call_send_dtmf(call, tone[0]);
    } else if (method == "transferCall" || method == "transferCallToCall") {
      if (active_recordings.count(call) || !CanJoin(call) || linphone_call_get_conference(call)) {
        Fail(message, "INVALID_CALL_STATE", "Transfer requires a running or held standalone call.");
        return;
      }
      if (method == "transferCall") {
        const char* uri = StringArgument(args, "uri");
        if (!IsSipUri(uri)) {
          Fail(message, "INVALID_ARGUMENT", "Transfer destination must be a SIP or SIPS URI.");
          return;
        }
        LinphonePtr<LinphoneAddress, linphone_address_unref> address(
            linphone_factory_create_address(linphone_factory_get(), uri), linphone_address_unref);
        if (!address) {
          Fail(message, "INVALID_ARGUMENT", "The SDK rejected the SIP destination.");
          return;
        }
        rc = linphone_call_transfer_to(call, address.get());
      } else {
        const char* id = StringArgument(args, "targetCallId");
        auto* target = id ? FindCall(id) : nullptr;
        if (!target || target == call || active_recordings.count(target) || !CanJoin(target) ||
            linphone_call_get_conference(target)) {
          Fail(message, "INVALID_CALL_STATE", "Choose a different running or held standalone call.");
          return;
        }
        rc = linphone_call_transfer_to_another(call, target);
      }
    }
    if (rc != 0) {
      Fail(message, "SDK_ERROR", "Liblinphone rejected this call operation.");
      return;
    }
    Success(message);
  }

  void Recording(FlMethodCall* message, FlValue* args, bool start) {
    auto* call = RequireCall(message, args);
    if (!call) return;
    const std::string id = CallId(call);
    LinphonePtr<LinphoneCall, linphone_call_unref> keep(linphone_call_ref(call), linphone_call_unref);
    if (start) {
      const char* path = StringArgument(args, "filePath");
      const auto armed = recording_paths.find(call);
      if (!path || armed == recording_paths.end() || armed->second != path) {
        Fail(message, "RECORDING_PATH_NOT_ARMED",
             "Provide the same path you supplied when dialing or answering.");
        return;
      }
      if (linphone_call_get_state(call) != LinphoneCallStateStreamsRunning ||
          linphone_call_get_conference(call) || active_recordings.count(call)) {
        Fail(message, "INVALID_CALL_STATE",
             "Recording requires an unrecorded, running standalone call.");
        return;
      }
      if (!IsRecordPath(path)) {
        Fail(message, "INVALID_RECORDING_PATH", "The recording file cannot be created.");
        return;
      }
      if (!ReserveRecording(path)) {
        Fail(message, "RECORDING_FILE_ERROR", "The recording file could not be reserved.");
        return;
      }
      linphone_call_start_recording(call);
      if (!IsLive(linphone_call_get_state(call)) || !IsRecording(call)) {
        unlink(path);
        Emit("recording", "Failed", "callId", id.c_str());
        Fail(message, "RECORDING_START_FAILED", "The SDK recorder did not start.");
        return;
      }
      active_recordings.emplace(call, path);
      started_recordings[call] = path;
      Emit("recording", "Started", "callId", id.c_str());
      Success(message);
      return;
    }
    const auto found = active_recordings.find(call);
    if (found == active_recordings.end()) {
      Fail(message, "NOT_RECORDING", "This call is not being recorded.");
      return;
    }
    const std::string path = std::move(found->second);
    active_recordings.erase(found);
    linphone_call_stop_recording(call);
    const bool written = RecordingHasPayload(path.c_str());
    Emit("recording", written ? "Stopped" : "Failed", "callId", id.c_str());
    if (!written) {
      Fail(message, "RECORDING_FILE_ERROR", "The recorder produced no audio data.");
      return;
    }
    Success(message);
  }

  void CreateConference(FlMethodCall* message, FlValue* args) {
    PollConference();
    if (conference) {
      Fail(message, "CONFERENCE_ACTIVE", "End the current local conference first.");
      return;
    }
    FlValue* ids = Argument(args, "callIds");
    if (ids == nullptr || fl_value_get_type(ids) != FL_VALUE_TYPE_LIST ||
        fl_value_get_length(ids) < 2 || fl_value_get_length(ids) > kMaxCalls) {
      Fail(message, "INVALID_ARGUMENT", "Choose at least two existing calls.");
      return;
    }
    std::vector<LinphonePtr<LinphoneCall, linphone_call_unref>> selected;
    std::unordered_set<LinphoneCall*> seen;
    for (size_t i = 0; i < fl_value_get_length(ids); ++i) {
      auto* value = fl_value_get_list_value(ids, i);
      if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
        Fail(message, "INVALID_ARGUMENT", "Conference call IDs must be strings.");
        return;
      }
      auto* call = FindCall(fl_value_get_string(value));
      if (!call || !seen.insert(call).second || !CanJoin(call) ||
          linphone_call_get_conference(call) || active_recordings.count(call) || IsRecording(call)) {
        Fail(message, "INVALID_CALL_STATE",
             "Choose distinct running or held calls that are not being recorded.");
        return;
      }
      for (const auto& other : selected) {
        if (HasSameRemote(other.get(), call)) {
          Fail(message, "INVALID_CALL_STATE",
               "Conference calls need different remote SIP addresses.");
          return;
        }
      }
      selected.emplace_back(linphone_call_ref(call), linphone_call_unref);
    }
    if (JoiningInterruptsRecording(core)) {
      Fail(message, "RECORDING_ACTIVE", "Stop recording the current call before merging.");
      return;
    }
    audio_monitor.Prepare();
    conference.reset(CreateLocalConference(core));
    if (!conference) {
      Fail(message, "SDK_ERROR", "The SDK could not create a local conference.");
      return;
    }
    conference_id = NextId("conference");
    std::vector<LinphoneCall*> legs;
    for (const auto& call : selected) legs.push_back(call.get());
    if (!MergeCalls(conference.get(), legs)) {
      // Keep the ID of a mixer that still has calls visible to the app.
      const bool live = !ReadLocalConference(core, conference.get()).calls.empty();
      if (live) audio_monitor.Commit(conference_id);
      PollConference(true, live ? "RollbackFailed" : nullptr);
      Fail(message, "CONFERENCE_START_FAILED", "The SDK could not merge all selected calls.");
      return;
    }
    for (auto* leg : legs) {  // The conference rules now.
      muted_calls.erase(leg);
      SetCallSpeakerMute(leg, false);  // A leg that resumed on the way may have kept it.
    }
    audio_monitor.Commit(conference_id);
    g_autoptr(FlValue) result = fl_value_new_string(conference_id.c_str());
    fl_method_call_respond_success(message, result, nullptr);
    PollConference(true);
  }

  void StartConferenceRecording(FlMethodCall* message, FlValue* args) {
    if (!conference_recording.empty()) {
      Fail(message, "RECORDING_ACTIVE", "This conference is already being recorded.");
      return;
    }
    const char* path = StringArgument(args, "filePath");
    if (!IsRecordPath(path)) {
      Fail(message, "INVALID_RECORDING_PATH",
           "Use a new absolute .wav path in a writable directory.");
      return;
    }
    if (!ReserveRecording(path)) {
      Fail(message, "RECORDING_FILE_ERROR", "The recording file could not be reserved.");
      return;
    }
    if (!StartConferenceRecorder(conference.get(), path)) {
      unlink(path);
      Emit("recording", "Failed", "conferenceId", conference_id.c_str());
      Fail(message, "RECORDING_START_FAILED", "The SDK recorder did not start.");
      return;
    }
    conference_recording = path;
    Emit("recording", "Started", "conferenceId", conference_id.c_str());
    Success(message);
  }

  void OperateConference(FlMethodCall* message, FlValue* args, std::string_view method) {
    PollConference();
    const char* id = StringArgument(args, "conferenceId");
    if (!id || !conference || conference_id != id) {
      Fail(message, "NO_CONFERENCE", "This local conference is not active.");
      return;
    }
    auto* conf = conference.get();
    bool ok = false;
    if (method != "endConference" && method != "removeConferenceCall" &&
        linphone_conference_get_state(conf) != LinphoneConferenceStateCreated) {
      Fail(message, "INVALID_CONFERENCE_STATE", "This local conference is not active.");
      return;
    }
    if (method == "startConferenceRecording") {
      StartConferenceRecording(message, args);
      return;
    }
    if (method == "stopConferenceRecording") {
      if (conference_recording.empty()) {
        Fail(message, "NOT_RECORDING", "This conference is not being recorded.");
      } else if (!FinishConferenceRecording()) {
        Fail(message, "RECORDING_FILE_ERROR", "The recorder produced no audio data.");
      } else {
        Success(message);
      }
      return;
    }
    if (method == "endConference") {
      FinishConferenceRecording();
      MonitorAudio(ReadLocalConference(core, conf), true);
      ok = linphone_conference_terminate(conf) == 0;
    } else if (method == "setConferenceMicrophoneMuted") {
      FlValue* muted = Argument(args, "muted");
      if (!muted || fl_value_get_type(muted) != FL_VALUE_TYPE_BOOL) {
        Fail(message, "INVALID_ARGUMENT", "Provide a boolean muted value.");
        return;
      }
      ok = SetMixerMicrophoneMuted(conf, fl_value_get_bool(muted));
    } else if (method == "leaveConference") {
      ok = LeaveLocalMixer(conf);
    } else if (method == "rejoinConference") {
      if (!linphone_conference_is_in(conf) && JoiningInterruptsRecording(core)) {
        Fail(message, "RECORDING_ACTIVE", "Stop recording the current call before rejoining.");
        return;
      }
      ok = JoinLocalMixer(conf);
    } else {
      auto* call = RequireCall(message, args);
      if (!call) return;
      if (method == "addConferenceCall") {
        if (!CanJoin(call) || linphone_call_get_conference(call) ||
            active_recordings.count(call) || IsRecording(call)) {
          Fail(message, "INVALID_CALL_STATE", "This call cannot join the conference.");
          return;
        }
        if (ConferenceHasRemote(core, conf, call)) {
          Fail(message, "INVALID_CALL_STATE",
               "Conference calls need different remote SIP addresses.");
          return;
        }
        if (JoiningInterruptsRecording(core)) {
          Fail(message, "RECORDING_ACTIVE", "Stop recording the current call before merging.");
          return;
        }
        ok = AddConferenceCall(conf, call);
        // The SDK joins the local user for a running leg but not for a held
        // one. The snapshot shows it when another call blocks the audio.
        if (ok) {
          JoinLocalMixer(conf);
          // As in MergeCalls: the conference's microphone rules from here on.
          SetCallMute(call, false);
          SetCallSpeakerMute(call, false);
        }
      } else {
        if (linphone_call_get_conference(call) != conf) {
          Fail(message, "INVALID_CALL_STATE", "The call is not in this conference.");
          return;
        }
        ok = RemoveConferenceCall(conf, call);
      }
    }
    PollConference();
    if (!ok) {
      Fail(message, "SDK_ERROR", "The SDK rejected this conference operation.");
      return;
    }
    Success(message);
  }

  void AudioDevices(FlMethodCall* message, FlValue* args, bool select) {
    // With a callId only that call changes.
    LinphoneCall* only = nullptr;
    if (select && Given(Argument(args, "callId"))) {
      only = RequireCall(message, args);
      if (!only) return;
      if (linphone_call_get_conference(only)) {
        Fail(message, "INVALID_CALL_STATE", "A conference leg has no audio device of its own.");
        return;
      }
    }
    g_autoptr(FlValue) result = fl_value_new_list();
    const char* input = StringArgument(args, "inputId");
    const char* output = StringArgument(args, "outputId");
    if (select && (!core || (!input && !output) ||
        (Argument(args, "inputId") && !input) || (Argument(args, "outputId") && !output))) {
      Fail(message, "INVALID_ARGUMENT", "Start the SIP session and choose an audio device.");
      return;
    }
    if (select && !active_recordings.empty()) {
      Fail(message, "RECORDING_ACTIVE", "Stop recording before switching audio devices.");
      return;
    }
    LinphoneAudioDevice* selected_input = nullptr;
    LinphoneAudioDevice* selected_output = nullptr;
    const auto release_devices = [](bctbx_list_t* devices) {
      bctbx_list_free_with_data(devices, [](void* device) {
        linphone_audio_device_unref(static_cast<LinphoneAudioDevice*>(device));
      });
    };
    std::unique_ptr<bctbx_list_t, decltype(release_devices)> list(
        core ? linphone_core_get_extended_audio_devices(core) : nullptr, release_devices);
    for (auto* node = list.get(); node; node = bctbx_list_next(node)) {
      auto* dev = static_cast<LinphoneAudioDevice*>(bctbx_list_get_data(node));
      if (!dev) continue;
      const char* id = linphone_audio_device_get_id(dev);
      const char* name = linphone_audio_device_get_device_name(dev);
      if (!id || !*id) continue;
      const bool can_record = linphone_audio_device_has_capability(dev, LinphoneAudioDeviceCapabilityRecord);
      const bool can_play = linphone_audio_device_has_capability(dev, LinphoneAudioDeviceCapabilityPlay);
      if (select) {
        if (input && std::string_view(input) == id && can_record) selected_input = dev;
        if (output && std::string_view(output) == id && can_play) selected_output = dev;
      } else {
        g_autoptr(FlValue) row = fl_value_new_map();
        fl_value_set_string_take(row, "id", fl_value_new_string(id));
        fl_value_set_string_take(row, "name", fl_value_new_string(name ? name : id));
        SetOptional(row, "type", AudioRouteName(dev));
        fl_value_set_string_take(row, "canRecord", fl_value_new_bool(can_record));
        fl_value_set_string_take(row, "canPlay", fl_value_new_bool(can_play));
        fl_value_append_take(result, g_steal_pointer(&row));
      }
    }
    if (!select) {
      fl_method_call_respond_success(message, result, nullptr);
      return;
    }
    if ((input && !selected_input) || (output && !selected_output)) {
      Fail(message, "AUDIO_DEVICE_UNAVAILABLE", "The selected audio device is unavailable.");
      return;
    }
    if (only) {
      if (selected_input) linphone_call_set_input_audio_device(only, selected_input);
      if (selected_output) {
        linphone_call_set_output_audio_device(only, selected_output);
        call_outputs.insert(only);
      }
      Success(message);
      return;
    }
    if (selected_output) call_outputs.clear();
    if (selected_input) {
      linphone_core_set_default_input_audio_device(core, selected_input);
      linphone_core_set_input_audio_device(core, selected_input);
    }
    if (selected_output) {
      linphone_sdk_flutter::SetOutputDevice(core, conference.get(), selected_output,
                                            ringer_selected);
    }
    Success(message);
  }
};

using SessionHolder = std::shared_ptr<Session>;

Session* Get(gpointer data) { return static_cast<SessionHolder*>(data)->get(); }
void Drop(gpointer data) { delete static_cast<SessionHolder*>(data); }

FlMethodErrorResponse* Listen(FlEventChannel*, FlValue*, gpointer data) {
  Session* session = Get(data);
  session->listened = true;
  session->replay = true;
  return nullptr;
}

FlMethodErrorResponse* Cancel(FlEventChannel*, FlValue*, gpointer data) {
  Session* session = Get(data);
  session->listened = false;
  session->replay = false;
  return nullptr;
}

void OnMethod(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  Session* session = Get(data);
  const std::string_view method(fl_method_call_get_name(call));
  FlValue* args = fl_method_call_get_args(call);
  if (method == "register") session->AddAccount(call, args, true);
  else if (method == "addAccount") session->AddAccount(call, args, false);
  else if (method == "removeAccount") session->RemoveAccount(call, args);
  else if (method == "getAccounts") session->GetAccounts(call);
  else if (method == "unregister") session->Unregister(call);
  else if (method == "dial") session->Dial(call, args);
  else if (method == "answer") session->Answer(call);
  else if (method == "getManagedCapabilities") {
    g_autoptr(FlValue) capabilities = fl_value_new_list();
    for (const char* feature : {"multiCall", "recording", "doNotDisturb", "conference", "audioDevices", "transfer",
                                "conferencePresence", "conferenceRecording",
                                "conferenceStatistics", "callDetails", "callStatistics",
                                "audioCodecs", "natPolicy", "microphoneGain", "ringtone",
                                "ringerDevice", "conferenceMicrophone", "conferenceAudioSummary",
                                "playback", "userAgent", "registrationRefresh",
                                "multipleAccounts", "recordingDirectory", "endedCalls",
                                "accountOptions", "incomingCallTimeout", "callMicrophone",
                                "conferenceSpeakers", "audioLevels", "logs", "mediaEncryption",
                                "turn", "accountRouting", "callHeaders", "audioProcessing",
                                "callSpeaker", "dtmfMode", "tlsPolicy", "callAudioDevices"}) {
      fl_value_append_take(capabilities, fl_value_new_string(feature));
    }
    fl_method_call_respond_success(call, capabilities, nullptr);
  } else if (method == "getCalls") session->GetCalls(call);
  else if (method == "dialCall") session->Dial(call, args, true);
  else if (method == "answerCall") session->Answer(call, args, true);
  else if (method == "rejectCall" || method == "hangUpCall" ||
           method == "holdCall" || method == "resumeCall" ||
           method == "sendDtmf" ||
           method == "transferCall" || method == "transferCallToCall") {
    session->OperateCall(call, args, method);
  } else if (method == "setDoNotDisturb") session->SetDoNotDisturb(call, args);
  else if (method == "startRecording" || method == "stopRecording") {
    session->Recording(call, args, method == "startRecording");
  } else if (method == "createConference") session->CreateConference(call, args);
  else if (method == "addConferenceCall" || method == "removeConferenceCall" ||
           method == "leaveConference" || method == "rejoinConference" ||
           method == "startConferenceRecording" || method == "stopConferenceRecording" ||
           method == "setConferenceMicrophoneMuted" ||
           method == "endConference") {
    session->OperateConference(call, args, method);
  } else if (method == "getConference") {
    session->GetConference(call);
  } else if (method == "getConferenceStatistics") {
    session->GetConferenceStatistics(call, args);
  } else if (method == "getConferenceAudioSummary") session->GetConferenceAudioSummary(call);
  else if (method == "getCallStatistics") session->GetCallStatistics(call, args);
  else if (method == "getAudioCodecs") session->GetAudioCodecs(call);
  else if (method == "setAudioCodecs") session->SetAudioCodecs(call, args);
  else if (method == "setNatPolicy") session->SetNatPolicy(call, args);
  else if (method == "setMicrophoneGain") session->SetMicrophoneGain(call, args);
  else if (method == "setRingtone") session->SetRingtone(call, args);
  else if (method == "setRingerDevice") session->SetRingerDevice(call, args);
  else if (method == "setUserAgent") session->SetUserAgent(call, args);
  else if (method == "refreshRegistration") session->RefreshRegistration(call, args);
  else if (method == "setRecordingDirectory") session->SetRecordingDirectory(call, args);
  else if (method == "takeEndedCalls") session->TakeEndedCalls(call);
  else if (method == "setIncomingCallTimeout") session->SetIncomingCallTimeout(call, args);
  else if (method == "setCallMicrophoneMuted") session->SetCallMicrophoneMuted(call, args);
  else if (method == "setLogLevel") session->SetLogLevel(call, args);
  else if (method == "setMediaEncryption") session->SetMediaEncryption(call, args);
  else if (method == "setDtmfMode") session->SetDtmfMode(call, args);
  else if (method == "setAudioProcessing") session->SetAudioProcessing(call, args);
  else if (method == "setSpeakerGain") session->SetSpeakerGain(call, args);
  else if (method == "setTlsPolicy") session->SetTlsPolicy(call, args);
  else if (method == "setCallSpeakerMuted") session->SetCallSpeakerMuted(call, args);
  else if (method == "getCallHeader") session->GetCallHeader(call, args);
  else if (method == "startPlayback") session->StartPlayback(call, args);
  else if (method == "stopPlayback") {
    session->playback.Stop();
    Success(call);
  } else if (method == "isPlaybackActive") {
    g_autoptr(FlValue) active = fl_value_new_bool(session->playback.active());
    fl_method_call_respond_success(call, active, nullptr);
  } else if (method == "getAudioDevices" || method == "setAudioDevices") {
    session->AudioDevices(call, args, method == "setAudioDevices");
  }
  else if (method == "shutdown") {
    session->Stop();
    Success(call);
  } else if (method == "requestMicrophonePermission") {
    // Unsandboxed Linux uses OS-level device ACLs and audio server access.
    // There is no desktop runtime prompt the Flutter plugin can invoke.
    g_autoptr(FlValue) no_prompt_required = fl_value_new_bool(TRUE);
    fl_method_call_respond_success(call, no_prompt_required, nullptr);
  } else if (method == "hangUp") {
    LinphoneCall* current = session->ActiveCall();
    if (current == nullptr) {
      Fail(call, "NO_CALL", "There is no active call.");
    } else if (linphone_call_terminate(current) != 0) {
      Fail(call, "SDK_ERROR", "The SDK could not end this call.");
    } else {
      Success(call);
    }
  } else if (method == "mute") {
    FlValue* muted = Argument(args, "muted");
    LinphoneCall* current = session->ActiveCall();
    if (muted == nullptr || fl_value_get_type(muted) != FL_VALUE_TYPE_BOOL) {
      Fail(call, "INVALID_ARGUMENT", "Provide a boolean muted value.");
    } else if (current == nullptr) {
      Fail(call, "NO_CALL", "There is no active call.");
    } else {
      session->SetCallMute(current, fl_value_get_bool(muted));
      Success(call);
    }
  } else if (method == "startForegroundService" || method == "stopForegroundService" ||
             method == "isForegroundServiceRunning" ||
             method == "requestNotificationPermission" || method == "canUseFullScreenIntent" ||
             method == "openFullScreenIntentSettings") {
    Fail(call, "UNSUPPORTED", "Only Android has a foreground service.");
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

}  // namespace

void linphone_sdk_flutter_linux_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  FlBinaryMessenger* messenger = fl_plugin_registrar_get_messenger(registrar);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) methods =
      fl_method_channel_new(messenger, kMethods, FL_METHOD_CODEC(codec));
  g_autoptr(FlEventChannel) events =
      fl_event_channel_new(messenger, kEvents, FL_METHOD_CODEC(codec));
  auto session = std::make_shared<Session>(events);
  fl_method_channel_set_method_call_handler(methods, OnMethod,
                                            new SessionHolder(session), Drop);
  fl_event_channel_set_stream_handlers(events, Listen, Cancel,
                                       new SessionHolder(session), Drop);
}
