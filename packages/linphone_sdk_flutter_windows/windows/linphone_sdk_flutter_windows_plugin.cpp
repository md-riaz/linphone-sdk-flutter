#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <windows.h>

#include "include/linphone_sdk_flutter_windows/linphone_sdk_flutter_windows_plugin_c_api.h"
#include "accounts.h"
#include "call_details.h"
#include "conference_audio_summary.h"
#include "cpu_features.h"
#include "incoming_call_policy.h"
#include "local_conference.h"
#include "log_relay.h"
#include "managed_settings.h"
#include "sip_rules.h"

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <optional>
#include <random>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include <bctoolbox/list.h>
#include <bctoolbox/port.h>
#include <linphone/linphonecore.h>

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using MethodResult = flutter::MethodResult<EncodableValue>;
using Clock = std::chrono::steady_clock;

template <class T, void (*Unref)(T*)>
using LinphonePtr = std::unique_ptr<T, decltype(Unref)>;

using Address = LinphonePtr<LinphoneAddress, linphone_address_unref>;
using AccountParams =
    LinphonePtr<LinphoneAccountParams, linphone_account_params_unref>;
using CallParams = LinphonePtr<LinphoneCallParams, linphone_call_params_unref>;
using CallRef = LinphonePtr<LinphoneCall, linphone_call_unref>;

using Conference = LinphonePtr<LinphoneConference, linphone_conference_unref>;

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

constexpr UINT kIterateIntervalMs = 20;
constexpr int kMaxCalls = 8;
constexpr int64_t kUnregisterTimeoutUs = 8 * 1000 * 1000;

int64_t NowUs() {
  return std::chrono::duration_cast<std::chrono::microseconds>(
             Clock::now().time_since_epoch())
      .count();
}

bool TerminalCall(LinphoneCallState state) {
  return state == LinphoneCallStateEnd || state == LinphoneCallStateError ||
         state == LinphoneCallStateReleased;
}

std::string PathUtf8(const std::filesystem::path& path) {
  const auto bytes = path.u8string();
  return {reinterpret_cast<const char*>(bytes.data()), bytes.size()};
}

bool ClosedConference(LinphoneConferenceState state) {
  return state == LinphoneConferenceStateCreationFailed ||
         state == LinphoneConferenceStateTerminated ||
         state == LinphoneConferenceStateDeleted;
}

bool CallIsRecording(const LinphoneCall* call) {
  const auto* params = linphone_call_get_params(call);
  return params && linphone_call_params_is_recording(params);
}

bool MixableCall(LinphoneCallState state) {
  return state == LinphoneCallStateStreamsRunning ||
         state == LinphoneCallStatePaused;
}

const char* ConferenceState(LinphoneConferenceState state) {
#define MAP_STATE(name) case LinphoneConferenceState##name: return #name
  switch (state) {
    MAP_STATE(None);
    MAP_STATE(Instantiated);
    MAP_STATE(CreationPending);
    MAP_STATE(Created);
    MAP_STATE(CreationFailed);
    MAP_STATE(TerminationPending);
    MAP_STATE(Terminated);
    MAP_STATE(TerminationFailed);
    MAP_STATE(Deleted);
  }
#undef MAP_STATE
  return nullptr;
}

void AddRemoteIdentity(EncodableMap& value, const LinphoneCall* call) {
  const auto* remote = linphone_call_get_remote_address(call);
  if (!remote) return;
  if (auto* uri = linphone_address_as_string_uri_only(remote)) {
    value.emplace(EncodableValue("remoteUri"), EncodableValue(uri));
    bctbx_free(uri);
  }
  if (const auto* display = linphone_address_get_display_name(remote)) {
    value.emplace(EncodableValue("remoteDisplayName"), EncodableValue(display));
  }
}

std::filesystem::path PathFromUtf8(const std::string& value) {
  return std::filesystem::path(std::u8string(value.begin(), value.end()));
}

bool HasRecordedAudio(const std::string& path) {
  try {
    std::error_code ec;
    const auto file = PathFromUtf8(path);
    const auto size = std::filesystem::file_size(file, ec);
    if (ec || size <= 44) return false;
    std::ifstream stream(file, std::ios::binary);
    std::array<char, 12> header{};
    stream.read(header.data(), static_cast<std::streamsize>(header.size()));
    return stream && std::string_view(header.data(), 4) == "RIFF" &&
           std::string_view(header.data() + 8, 4) == "WAVE";
  } catch (const std::filesystem::filesystem_error&) {
    return false;
  }
}

void FreeAudioDevices(bctbx_list_t* devices) {
  bctbx_list_free_with_data(devices, [](void* device) {
    linphone_audio_device_unref(static_cast<LinphoneAudioDevice*>(device));
  });
}

bool FreshRecordingPath(const std::string& value) {
  try {
    const auto path = PathFromUtf8(value);
    const auto root = path.root_name().wstring();
    if (!path.is_absolute() || root.size() != 2 || root[1] != L':' ||
        path.extension() != L".wav" || path.lexically_normal() != path) {
      return false;
    }
    std::error_code ec;
    if (!std::filesystem::is_directory(path.parent_path(), ec) || ec) {
      return false;
    }
    const auto status = std::filesystem::symlink_status(path, ec);
    return status.type() == std::filesystem::file_type::not_found &&
           (!ec || ec == std::errc::no_such_file_or_directory);
  } catch (const std::filesystem::filesystem_error&) {
    return false;
  }
}

const char* RegistrationState(LinphoneRegistrationState state) {
  switch (state) {
    case LinphoneRegistrationNone: return "None";
    case LinphoneRegistrationProgress: return "Progress";
    case LinphoneRegistrationOk: return "Ok";
    case LinphoneRegistrationCleared: return "Cleared";
    case LinphoneRegistrationFailed: return "Failed";
    case LinphoneRegistrationRefreshing: return "Refreshing";
  }
  return nullptr;
}

const char* CallState(LinphoneCallState state) {
#define MAP_CALL_STATE(s) case LinphoneCallState##s: return #s
  switch (state) {
    MAP_CALL_STATE(Idle);
    MAP_CALL_STATE(IncomingReceived);
    MAP_CALL_STATE(PushIncomingReceived);
    MAP_CALL_STATE(OutgoingInit);
    MAP_CALL_STATE(OutgoingProgress);
    MAP_CALL_STATE(OutgoingRinging);
    MAP_CALL_STATE(OutgoingEarlyMedia);
    MAP_CALL_STATE(Connected);
    MAP_CALL_STATE(StreamsRunning);
    MAP_CALL_STATE(Pausing);
    MAP_CALL_STATE(Paused);
    MAP_CALL_STATE(Resuming);
    MAP_CALL_STATE(Referred);
    MAP_CALL_STATE(Error);
    MAP_CALL_STATE(End);
    MAP_CALL_STATE(PausedByRemote);
    MAP_CALL_STATE(UpdatedByRemote);
    MAP_CALL_STATE(IncomingEarlyMedia);
    MAP_CALL_STATE(Updating);
    MAP_CALL_STATE(Released);
    MAP_CALL_STATE(EarlyUpdatedByRemote);
    MAP_CALL_STATE(EarlyUpdating);
  }
#undef MAP_CALL_STATE
  return nullptr;
}

// Leaves the key out when the value is missing.
void SetOptional(EncodableMap& map, const char* key, const std::optional<int64_t>& value) {
  if (value) map[EncodableValue(key)] = EncodableValue(*value);
}

void SetOptional(EncodableMap& map, const char* key, const std::optional<double>& value) {
  if (value) map[EncodableValue(key)] = EncodableValue(*value);
}

void SetOptional(EncodableMap& map, const char* key, const char* value) {
  if (value && *value) map[EncodableValue(key)] = EncodableValue(value);
}

void SetResult(EncodableMap& map, const SipResult& sip) {
  if (sip.empty()) return;
  EncodableMap value;
  if (sip.sip_code > 0) value[EncodableValue("sipCode")] = EncodableValue(sip.sip_code);
  SetOptional(value, "reason", sip.reason);
  SetOptional(value, "message", sip.message.c_str());
  if (sip.retry_after_seconds > 0) {
    value[EncodableValue("retryAfterSeconds")] = EncodableValue(sip.retry_after_seconds);
  }
  map[EncodableValue("result")] = EncodableValue(std::move(value));
}

void AddDetails(EncodableMap& map, const CallDetails& details) {
  EncodableMap value;
  if (details.remote_held) {
    value[EncodableValue("remoteHeld")] = EncodableValue(*details.remote_held);
  }
  if (details.transfer_state) {
    SetOptional(value, "transferState", CallState(*details.transfer_state));
  }
  SetOptional(value, "outcome", details.outcome);
  SetResult(value, details.result);
  SetOptional(value, "inputDeviceId", details.input_device_id.c_str());
  SetOptional(value, "outputDeviceId", details.output_device_id.c_str());
  map[EncodableValue("details")] = EncodableValue(std::move(value));
}

const EncodableValue* FindArgument(
    const flutter::MethodCall<EncodableValue>& call, const char* key) {
  const auto* args =
      call.arguments() ? std::get_if<EncodableMap>(call.arguments()) : nullptr;
  if (!args) return nullptr;
  const auto it = args->find(EncodableValue(key));
  return it == args->end() ? nullptr : &it->second;
}

const std::string* GetString(const flutter::MethodCall<EncodableValue>& call,
                             const char* key) {
  const auto* value = FindArgument(call, key);
  const auto* str = value ? std::get_if<std::string>(value) : nullptr;
  if (!str || str->empty() || str->find('\0') != std::string::npos) {
    return nullptr;
  }
  return str;
}

// True when the argument is there and is not null.
bool HasArgument(const flutter::MethodCall<EncodableValue>& call, const char* key) {
  const auto* value = FindArgument(call, key);
  return value && !std::holds_alternative<std::monostate>(*value);
}

// Dart sends an integer as 32 or 64 bits, depending on its size.
std::optional<int64_t> GetInteger(const flutter::MethodCall<EncodableValue>& call,
                                  const char* key) {
  const auto* value = FindArgument(call, key);
  if (!value) return std::nullopt;
  if (const auto* narrow = std::get_if<int32_t>(value)) return *narrow;
  if (const auto* wide = std::get_if<int64_t>(value)) return *wide;
  return std::nullopt;
}

using Headers = std::vector<std::pair<std::string, std::string>>;

// The optional headers argument: a map of header names to values. No value when
// one of them may not go into a SIP request.
std::optional<Headers> HeadersArgument(const flutter::MethodCall<EncodableValue>& call) {
  Headers headers;
  if (!HasArgument(call, "headers")) return headers;
  const auto* map = std::get_if<EncodableMap>(FindArgument(call, "headers"));
  if (!map) return std::nullopt;
  for (const auto& [key, value] : *map) {
    const auto* name = std::get_if<std::string>(&key);
    const auto* text = std::get_if<std::string>(&value);
    if (!name || !text || !IsExtraHeader(*name, *text)) return std::nullopt;
    headers.emplace_back(*name, *text);
  }
  return headers;
}

constexpr char kBadHeaders[] =
    "Use header names that the SIP stack does not write itself and values on one line.";

std::optional<std::string> CodePagePath(const std::wstring& wide) {
  const UINT page = GetACP();
  const bool utf8 = page == CP_UTF8;
  const DWORD flags = utf8 ? WC_ERR_INVALID_CHARS : WC_NO_BEST_FIT_CHARS;
  const int length = static_cast<int>(wide.size());
  BOOL replaced = FALSE;
  BOOL* check = utf8 ? nullptr : &replaced;
  const int size = WideCharToMultiByte(page, flags, wide.data(), length, nullptr, 0,
                                       nullptr, check);
  if (size <= 0 || replaced) return std::nullopt;
  std::string narrow(static_cast<std::size_t>(size), '\0');
  if (WideCharToMultiByte(page, flags, wide.data(), length, narrow.data(), size,
                          nullptr, check) != size) {
    return std::nullopt;
  }
  return narrow;
}

// The SDK opens files with the narrow C functions, which read the process's
// code page, not UTF-8. When that code page cannot hold the path, the short
// (8.3) form of its existing folder is tried. Empty when neither fits.
std::optional<std::string> SdkPath(const std::filesystem::path& path) {
  if (auto narrow = CodePagePath(path.native())) return narrow;
  std::wstring buffer(32768, L'\0');
  const auto size = static_cast<DWORD>(buffer.size());
  const DWORD count = GetShortPathNameW(path.parent_path().c_str(), buffer.data(), size);
  if (count == 0 || count >= size) return std::nullopt;
  buffer.resize(count);
  return CodePagePath((std::filesystem::path(buffer) / path.filename()).native());
}

constexpr char kUnsupportedPath[] =
    "The system code page cannot hold this path. Use another folder, or set "
    "activeCodePage to UTF-8 in the app manifest.";

// Whether armed recordings can go into this folder. Opening it for FILE_ADD_FILE
// checks the right to create files there without creating one.
bool IsRecordingDirectory(const std::filesystem::path& directory) {
  const auto root = directory.root_name().wstring();
  if (!directory.is_absolute() || root.size() != 2 || root[1] != L':' ||
      !CanHoldRecordings(PathUtf8(directory))) {
    return false;
  }
  std::error_code error;
  if (!std::filesystem::is_directory(directory, error) || error) return false;
  const HANDLE handle = CreateFileW(
      directory.c_str(), FILE_ADD_FILE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;
  CloseHandle(handle);
  return SdkPath(directory / L"call.wav").has_value();
}

struct WavFile {
  std::string sdk_path;
  int sample_rate;
};

// An existing WAV file that the SDK can play.
std::optional<WavFile> PlayableWav(const std::string* value) {
  if (!value || !HasWavExtension(*value)) return std::nullopt;
  const auto path = PathFromUtf8(*value);
  std::error_code error;
  if (!path.is_absolute() || !std::filesystem::is_regular_file(path, error)) {
    return std::nullopt;
  }
  std::ifstream file(path, std::ios::binary);
  if (!file) return std::nullopt;
  const auto rate = linphone_sdk_flutter::ReadWavSampleRate(file);
  auto sdk_path = SdkPath(path);
  if (!rate || !sdk_path) return std::nullopt;
  return WavFile{std::move(*sdk_path), *rate};
}

Address ParseAddress(const std::string& uri, bool require_user) {
  // Reject stacked URI/header input and non-SIP schemes. Let Liblinphone
  // perform the actual URI parsing (including IPv6 and escaped characters).
  if ((uri.rfind("sip:", 0) != 0 && uri.rfind("sips:", 0) != 0) ||
      uri.find_first_of("\r\n") != std::string::npos) {
    return Address(nullptr, linphone_address_unref);
  }
  Address address(
      linphone_factory_create_address(linphone_factory_get(), uri.c_str()),
      linphone_address_unref);
  if (!address) return address;
  const char* domain = linphone_address_get_domain(address.get());
  const char* username = linphone_address_get_username(address.get());
  if (!domain || !*domain || (require_user && (!username || !*username))) {
    address.reset();
  }
  return address;
}

std::optional<LinphoneTransportType> ParseTransport(std::string_view value) {
  if (value == "udp") return LinphoneTransportUdp;
  if (value == "tcp") return LinphoneTransportTcp;
  if (value == "tls") return LinphoneTransportTls;
  return std::nullopt;
}

std::optional<std::filesystem::path> ExecutableSharePath() {
  std::wstring buffer(32768, L'\0');
  const auto size = static_cast<DWORD>(buffer.size());
  const DWORD count = GetModuleFileNameW(nullptr, buffer.data(), size);
  if (count == 0 || count >= size) return std::nullopt;
  buffer.resize(count);
  auto share = std::filesystem::path(buffer).parent_path() / L"share";
  std::error_code error;
  if (!std::filesystem::is_regular_file(share / L"linphone" / L"rootca.pem",
                                        error) ||
      !std::filesystem::is_regular_file(
          share / L"belr" / L"grammars" / L"sip_grammar.belr", error)) {
    return std::nullopt;
  }
  return share;
}

class Plugin final : public flutter::Plugin {
 public:
  explicit Plugin(flutter::BinaryMessenger* messenger)
      : methods_(messenger, "linphone_sdk_flutter/methods",
                 &flutter::StandardMethodCodec::GetInstance()),
        events_(messenger, "linphone_sdk_flutter/events",
                &flutter::StandardMethodCodec::GetInstance()) {
    methods_.SetMethodCallHandler(
        [this](const auto& call, auto result) { Handle(call, *result); });
    events_.SetStreamHandler(
        std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
            [this](const EncodableValue*,
                   std::unique_ptr<flutter::EventSink<EncodableValue>>&& sink)
                -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
              sink_ = std::move(sink);
              for (const auto& entry : accounts_.entries) {
                EmitRegistration(entry, linphone_account_get_state(entry.account));
              }
              for (auto* call : ActiveCalls()) {
                Emit("call", CallState(linphone_call_get_state(call)),
                     "callId", CallId(call), call);
              }
              if (conference_) {
                ReportConference();
              }
              if (!conference_recording_.empty()) {
                Emit("recording", "Started", "conferenceId", conference_id_);
              }
              return nullptr;
            },
            [this](const EncodableValue*)
                -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
              sink_.reset();
              return nullptr;
            }));
  }

  ~Plugin() override {
    methods_.SetMethodCallHandler(nullptr);
    events_.SetStreamHandler(nullptr);
    sink_.reset();
    Stop();
  }

 private:
  static std::map<UINT_PTR, Plugin*>& Timers() {
    static thread_local std::map<UINT_PTR, Plugin*> timers;
    return timers;
  }

  static void CALLBACK Tick(HWND, UINT, UINT_PTR id, DWORD) {
    const auto found = Timers().find(id);
    if (found == Timers().end()) return;
    auto* plugin = found->second;
    // All callbacks and Core operations are confined to the platform thread.
    if (!plugin->core_ || plugin->iterating_) return;
    plugin->iterating_ = true;
    linphone_core_iterate(plugin->core_);
    plugin->iterating_ = false;
    plugin->playback_.Poll();
    if (plugin->audio_route_changed_) {
      plugin->audio_route_changed_ = false;
      plugin->EmitCalls();
    }
    if (plugin->delete_conference_after_iterate_) {
      plugin->conference_.reset();
      plugin->conference_id_.clear();
      plugin->speakers_.Clear();
      plugin->delete_conference_after_iterate_ = false;
    }
    plugin->SyncConference();
    plugin->SendLogs();
    plugin->SendAudioFaults();
    for (const auto& entry : plugin->accounts_.entries) {
      if (entry.remove_at) entry.StopRegistering();
    }
    const int64_t now = NowUs();
    while (auto* entry = plugin->accounts_.FindIf([now](const SipAccountEntry& account) {
             return account.remove_at && now >= *account.remove_at;
           })) {
      // The server did not answer in time.
      if (entry->last_event_due) {
        plugin->EmitRegistration(*entry, LinphoneRegistrationFailed);
      }
      plugin->accounts_.Remove(plugin->core_, entry->account);
    }
  }

  // One event per entry, at most a batch per turn.
  void SendLogs() {
    if (!sink_) return;
    for (const LogEntry& entry : logs_.TakeLogs(200)) {
      EncodableMap value{
          {EncodableValue("type"), EncodableValue("log")},
          {EncodableValue("level"), EncodableValue(LogLevelName(entry.level))},
          {EncodableValue("message"), EncodableValue(entry.message)},
          {EncodableValue("timeMs"), EncodableValue(entry.time_ms)},
      };
      SetOptional(value, "domain", entry.domain.c_str());
      sink_->Success(EncodableValue(std::move(value)));
    }
  }

  // The device failures that the audio plugin only logs.
  void SendAudioFaults() {
    for (const auto& fault : logs_.TakeAudioFaults()) {
      if (!sink_) continue;
      EncodableMap detail{
          {EncodableValue("direction"), EncodableValue(fault.input ? "input" : "output")}};
      SetOptional(detail, "code", fault.code.c_str());
      sink_->Success(EncodableValue(EncodableMap{
          {EncodableValue("kind"), EncodableValue("audioFault")},
          {EncodableValue("state"), EncodableValue("Failed")},
          {EncodableValue("audioFault"), EncodableValue(std::move(detail))},
      }));
    }
  }

  static void OnRegistration(LinphoneCore* core, LinphoneAccount* account,
                             LinphoneRegistrationState state, const char*) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    auto* entry = plugin ? plugin->accounts_.Find(account) : nullptr;
    if (!entry) return;
    plugin->EmitRegistration(*entry, state);
    // Do not mutate the account list while inside a native SDK callback.
    if (entry->remove_at && (state == LinphoneRegistrationCleared ||
                             state == LinphoneRegistrationFailed)) {
      entry->remove_at = NowUs();
      entry->last_event_due = false;
    }
  }

  static void OnCall(LinphoneCore* core, LinphoneCall* call,
                     LinphoneCallState state, const char*) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (!plugin) return;
    if (plugin->hidden_calls_.count(call)) {
      if (state == LinphoneCallStateReleased) plugin->hidden_calls_.erase(call);
      return;
    }
    if (state == LinphoneCallStatePushIncomingReceived && plugin->dnd_ &&
        !plugin->call_ids_.count(call)) {
      return;
    }
    if (ShouldAutoDeclineIncomingCall(plugin->dnd_,
                                      plugin->call_ids_.count(call) != 0, state)) {
      plugin->hidden_calls_.insert(call);
      // Suppress the incoming UI event before the SDK can synchronously send
      // End/Released. BUSY leaves all existing call legs untouched.
      if (linphone_call_decline(call, LinphoneReasonBusy) != 0) {
        plugin->hidden_calls_.erase(call);
        plugin->playback_.Stop();  // The call is visible after all.
        const auto id = plugin->CallId(call);
        plugin->Emit("call", "DndDeclineFailed", "callId", id, call);
        plugin->Emit("call", CallState(state), "callId", id, call);
      }
      return;
    }
    const auto id = plugin->CallId(call);
    // The new audio stream of a call that was muted without one starts open.
    if (!TerminalCall(state) && plugin->muted_calls_.count(call) &&
        !linphone_call_get_conference(call) && !linphone_call_get_microphone_muted(call)) {
      linphone_call_set_microphone_muted(call, TRUE);
    }
    if (!TerminalCall(state) && plugin->speaker_muted_calls_.count(call) &&
        !linphone_call_get_conference(call) && !linphone_call_get_speaker_muted(call)) {
      linphone_call_set_speaker_muted(call, TRUE);
    }
    // Before the event, so that the app can take it while it handles the event.
    // Released follows End or Error and adds nothing.
    if (state == LinphoneCallStateEnd || state == LinphoneCallStateError) {
      plugin->KeepEndedCall(call);
    }
    plugin->Emit("call", CallState(state), "callId", id, call);
    if (state == LinphoneCallStateReleased) {
      const auto entry = plugin->armed_recordings_.find(call);
      if (entry != plugin->armed_recordings_.end() && entry->second.active) {
        plugin->Emit("recording", HasRecordedAudio(entry->second.path) ? "Stopped" : "Failed",
                     "callId", id);
      }
      plugin->call_ids_.erase(call);
      plugin->call_accounts_.erase(call);
      plugin->muted_calls_.erase(call);
      plugin->speaker_muted_calls_.erase(call);
      plugin->call_outputs_.erase(call);
      plugin->armed_recordings_.erase(call);
    }
  }

  // The SDK rings before it reports the call state, so stop the playback here.
  static void OnCallCreated(LinphoneCore* core, LinphoneCall* call) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (!plugin || (plugin->dnd_ && linphone_call_get_dir(call) == LinphoneCallIncoming)) {
      return;
    }
    plugin->playback_.Stop();
  }

  static void OnTransfer(LinphoneCore* core, LinphoneCall* call, LinphoneCallState) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (!plugin || plugin->hidden_calls_.count(call) || !plugin->call_ids_.count(call)) {
      return;
    }
    plugin->Emit("call", CallState(linphone_call_get_state(call)), "callId",
                 plugin->CallId(call), call);
  }

  // The SDK reports one switch several times, so Tick sends the events.
  static void OnAudioDevice(LinphoneCore* core, LinphoneAudioDevice*) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (plugin) plugin->audio_route_changed_ = true;
  }

  // Also reported while the Core starts, before the app can know any device.
  static void OnAudioDeviceList(LinphoneCore* core) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (plugin && linphone_core_get_global_state(core) == LinphoneGlobalOn) {
      plugin->Emit("audioDevices", "Changed");
    }
  }

  void EmitCalls() {
    for (auto* call : ActiveCalls()) {
      Emit("call", CallState(linphone_call_get_state(call)), "callId", CallId(call), call);
    }
  }

  static void OnConference(LinphoneCore* core, LinphoneConference* conference,
                           LinphoneConferenceState state) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (plugin && plugin->conference_.get() == conference) {
      plugin->ReportConference(ConferenceState(state));
      // Release our reference after callbacks return, not while liblinphone
      // is still dispatching callbacks for this conference.
      if (state == LinphoneConferenceStateDeleted) {
        plugin->delete_conference_after_iterate_ = true;
      }
    }
  }

  void Emit(const char* kind, const char* state, const char* id_key = nullptr,
            const std::string& id = {}, LinphoneCall* call = nullptr,
            const EncodableValue* snapshot = nullptr,
            const SipAccountEntry* account = nullptr) {
    if (!sink_ || !state) return;
    EncodableMap value{
        {EncodableValue("kind"), EncodableValue(kind)},
        {EncodableValue("state"), EncodableValue(state)},
    };
    if (id_key) value.emplace(EncodableValue(id_key), EncodableValue(id));
    if (account) {
      value.emplace(EncodableValue("accountId"), EncodableValue(account->id));
      SetResult(value, ReadSipResult(linphone_account_get_error_info(account->account)));
    }
    if (call) {
      AddAccountId(value, call);
      AddRemoteIdentity(value, call);
      AddDetails(value, ReadCallDetails(call));
      if (conference_ && linphone_call_get_conference(call) == conference_.get()) {
        value.emplace(EncodableValue("conferenceId"), EncodableValue(conference_id_));
      }
    }
    if (snapshot) value.emplace(EncodableValue("conference"), *snapshot);
    sink_->Success(EncodableValue(value));
  }

  void EmitRegistration(const SipAccountEntry& account, LinphoneRegistrationState state) {
    Emit("registration", RegistrationState(state), nullptr, {}, nullptr, nullptr, &account);
  }

  // Null when the SDK matched no account. Kept per call, so that a call keeps
  // its account ID until it is released.
  const std::string* AccountId(LinphoneCall* call) {
    auto found = call_accounts_.find(call);
    if (found == call_accounts_.end()) {
      const auto* params = linphone_call_get_params(call);
      auto* entry =
          params ? accounts_.Find(linphone_call_params_get_account(params)) : nullptr;
      if (!entry) return nullptr;
      found = call_accounts_.emplace(call, entry->id).first;
    }
    return &found->second;
  }

  void AddAccountId(EncodableMap& map, LinphoneCall* call) {
    if (const auto* id = AccountId(call)) {
      map.emplace(EncodableValue("accountId"), EncodableValue(*id));
    }
  }

  EncodableValue ConferenceValue(const LocalConferenceSnapshot& snapshot) {
    const char* state = ConferenceState(snapshot.state);
    EncodableList calls;
    for (auto* call : snapshot.calls) calls.emplace_back(CallId(call));
    EncodableList speaking;
    for (auto* call : snapshot.speaking) speaking.emplace_back(CallId(call));
    return EncodableValue(EncodableMap{
        {EncodableValue("id"), EncodableValue(conference_id_)},
        {EncodableValue("state"), EncodableValue(state ? state : "Unknown")},
        {EncodableValue("joined"), EncodableValue(snapshot.joined)},
        {EncodableValue("microphoneMuted"), EncodableValue(snapshot.microphone_muted)},
        {EncodableValue("callIds"), EncodableValue(calls)},
        {EncodableValue("speakingCallIds"), EncodableValue(std::move(speaking))},
        {EncodableValue("localSpeaking"), EncodableValue(snapshot.local_speaking)},
    });
  }

  // Closes the mixed recording and reports the finished file once.
  bool FinishConferenceRecording() {
    if (conference_recording_.empty()) return false;
    const std::string path = std::move(conference_recording_);
    conference_recording_.clear();
    StopConferenceRecorder(conference_.get());
    const bool written = HasRecordedAudio(path);
    Emit("recording", written ? "Stopped" : "Failed", "conferenceId", conference_id_);
    return written;
  }

  LocalConferenceSnapshot ReadSnapshot() {
    auto snapshot = ReadLocalConference(core_, conference_.get());
    speakers_.Apply(core_, conference_.get(), snapshot);
    return snapshot;
  }

  // `event` can name a failed operation that leaves the native conference
  // state as it is; otherwise the event carries that state.
  void ReportConference(const char* event = nullptr) {
    if (!core_ || !conference_) return;
    last_conference_ = ReadSnapshot();
    if (last_conference_.state != LinphoneConferenceStateCreated) FinishConferenceRecording();
    MonitorAudio(last_conference_);
    if (ClosedConference(last_conference_.state)) audio_monitor_.End();
    const auto value = ConferenceValue(last_conference_);
    Emit("conference", event ? event : ConferenceState(last_conference_.state),
         "conferenceId", conference_id_, nullptr, &value);
  }

  // Reports membership, joined and microphone changes, which have no SDK state
  // callback.
  void SyncConference() {
    if (!core_ || !conference_ || delete_conference_after_iterate_) return;
    const auto snapshot = ReadSnapshot();
    MonitorAudio(snapshot);
    if (!(snapshot == last_conference_)) ReportConference();
  }

  void MonitorAudio(const LocalConferenceSnapshot& snapshot, bool last = false) {
    const bool sample = audio_monitor_.TakeSampleTurn() || last;
    for (auto* call : snapshot.calls) {
      audio_monitor_.AddLeg(CallId(call));
      if (sample) audio_monitor_.Sample(ReadLegStatistics(call));
    }
  }

  void GetConferenceAudioSummary(MethodResult& result) {
    SyncConference();
    const auto& summary = audio_monitor_.Read();
    if (!summary) {
      result.Success();
      return;
    }
    EncodableMap value{
        {EncodableValue("conferenceId"), EncodableValue(summary->conference_id)},
        {EncodableValue("durationMs"), EncodableValue(summary->duration_ms)},
        {EncodableValue("legCount"), EncodableValue(summary->leg_count)},
    };
    SetOptional(value, "worstLossPercent", summary->worst_loss_percent);
    SetOptional(value, "worstLatePercent", summary->worst_late_percent);
    SetOptional(value, "worstRemoteLossPercent", summary->worst_remote_loss_percent);
    SetOptional(value, "worstRoundTripMs", summary->worst_round_trip_ms);
    SetOptional(value, "worstJitterBufferMs", summary->worst_jitter_buffer_ms);
    SetOptional(value, "mixerCuts", summary->mixer_cuts);
    SetOptional(value, "mixerCutMs", summary->mixer_cut_ms);
    SetOptional(value, "jitterBufferResets", summary->jitter_buffer_resets);
    SetOptional(value, "worstTickerDelayMs", summary->worst_ticker_delay_ms);
    result.Success(EncodableValue(std::move(value)));
  }

  void GetConference(MethodResult& result) {
    if (!core_ || !conference_ || delete_conference_after_iterate_) {
      result.Success();
      return;
    }
    result.Success(ConferenceValue(ReadSnapshot()));
  }

  // Leaves out every value that the SDK has not measured.
  EncodableMap LegValue(LinphoneCall* call) {
    const auto leg = ReadLegStatistics(call);
    EncodableMap entry{{EncodableValue("callId"), EncodableValue(CallId(call))}};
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

  void GetCallStatistics(const flutter::MethodCall<EncodableValue>& args,
                         MethodResult& result) {
    const auto* id = GetString(args, "callId");
    if (!id) {
      result.Error("INVALID_ARGUMENT", "Provide a callId.");
      return;
    }
    auto* call = LookupCall(*id);
    if (!call) {
      result.Error("NO_CALL", "This call does not belong to the active SIP session.");
      return;
    }
    result.Success(EncodableValue(LegValue(call)));
  }

  void GetConferenceStatistics(const flutter::MethodCall<EncodableValue>& args,
                               MethodResult& result) {
    const auto* id = GetString(args, "conferenceId");
    if (!core_ || !conference_ || !id || *id != conference_id_ ||
        delete_conference_after_iterate_) {
      result.Error("CONFERENCE_NOT_FOUND", "The managed conference is not active.");
      return;
    }
    const auto snapshot = ReadLocalConference(core_, conference_.get());
    EncodableList legs;
    for (auto* call : snapshot.calls) legs.emplace_back(LegValue(call));
    EncodableMap value{
        {EncodableValue("conferenceId"), EncodableValue(conference_id_)},
        {EncodableValue("joined"), EncodableValue(snapshot.joined)},
        {EncodableValue("echoCancellationEnabled"),
         EncodableValue(linphone_core_echo_cancellation_enabled(core_) != 0)},
        {EncodableValue("legs"), EncodableValue(std::move(legs))},
    };
    SetOptional(value, "echoCancellerFilter", linphone_sdk_flutter::MixerEchoCanceller(core_));
    SetOptional(value, "inputRoute",
             AudioRouteName(linphone_conference_get_input_audio_device(conference_.get())));
    SetOptional(value, "outputRoute",
             AudioRouteName(linphone_conference_get_output_audio_device(conference_.get())));
    result.Success(EncodableValue(std::move(value)));
  }

  bool Start(MethodResult& result) {
    if (core_) return true;
    auto share = ExecutableSharePath();
    if (!share) {
      result.Error("SDK_RESOURCES_MISSING",
                   "Linphone runtime resources are missing from the app bundle.");
      return false;
    }
    auto* factory = linphone_factory_get();
    // Explicit paths also work when a shortcut starts the app with another CWD.
    linphone_factory_set_top_resources_dir(factory, PathUtf8(*share).c_str());
    linphone_factory_set_data_resources_dir(
        factory, PathUtf8(*share / L"linphone").c_str());
    linphone_factory_set_sound_resources_dir(
        factory, PathUtf8(*share / L"sounds" / L"linphone").c_str());
    const auto media = share->parent_path() / L"lib" / L"mediastreamer";
    linphone_factory_set_msplugins_dir(factory, PathUtf8(media / L"plugins").c_str());
    // A null config path keeps SIP credentials out of a persisted linphonerc.
    core_ = linphone_factory_create_core_3(factory, nullptr, nullptr, nullptr);
    if (!core_) {
      result.Error("SDK_ERROR", "Liblinphone could not create the core.");
      return false;
    }
    callbacks_ = linphone_factory_create_core_cbs(factory);
    if (!callbacks_) {
      Stop();
      result.Error("SDK_ERROR", "Liblinphone could not create its callbacks.");
      return false;
    }
    linphone_core_set_user_data(core_, this);
    linphone_core_cbs_set_account_registration_state_changed(
        callbacks_, &Plugin::OnRegistration);
    linphone_core_cbs_set_call_state_changed(callbacks_, &Plugin::OnCall);
    linphone_core_cbs_set_conference_state_changed(callbacks_, &Plugin::OnConference);
    linphone_core_cbs_set_call_created(callbacks_, &Plugin::OnCallCreated);
    linphone_core_cbs_set_transfer_state_changed(callbacks_, &Plugin::OnTransfer);
    linphone_core_cbs_set_audio_device_changed(callbacks_, &Plugin::OnAudioDevice);
    linphone_core_cbs_set_audio_devices_list_updated(callbacks_, &Plugin::OnAudioDeviceList);
    linphone_core_add_callbacks(core_, callbacks_);
    linphone_core_enable_video_capture(core_, FALSE);
    linphone_core_enable_video_display(core_, FALSE);
    linphone_core_enable_push_notification(core_, FALSE);
    linphone_core_set_max_calls(core_, kMaxCalls);
    linphone_sdk_flutter::UseBasicJitterBuffer(core_);
    // This adapter creates local mixers only, not a remote conference focus.
    linphone_config_set_string(linphone_core_get_config(core_), "misc",
                               "conference_type", "local");
    linphone_core_verify_server_certificates(core_, TRUE);
    linphone_core_verify_server_cn(core_, TRUE);

    // Merely loading the WebRTC plugin can crash a CPU without AVX2. Without the
    // plugin every stream uses Speex.
    if (linphone_sdk_flutter::CpuRunsAvx2()) {
      linphone_core_reload_ms_plugins(core_, PathUtf8(media / L"plugins-avx2").c_str());
    }
    linphone_sdk_flutter::UseStandaloneEchoCanceller(core_);

    audio_monitor_.Attach();
    logs_.Attach();
    if (linphone_core_start(core_) != 0) {
      Stop();
      result.Error("SDK_ERROR", "Liblinphone could not start the core.");
      return false;
    }
    const char* root_ca = linphone_core_get_root_ca(core_);
    default_root_ca_ = root_ca ? root_ca : "";
    ringtone_.Attach(core_);
    if (dnd_) ringtone_.Apply(core_, true);
    timer_ = SetTimer(nullptr, 0, kIterateIntervalMs, &Plugin::Tick);
    if (timer_ == 0) {
      Stop();
      result.Error("SDK_ERROR", "Could not schedule the SIP engine.");
      return false;
    }
    Timers().emplace(timer_, this);
    return true;
  }

  void Stop() {
    if (timer_) {
      const UINT_PTR id = timer_;
      timer_ = 0;
      Timers().erase(id);
      KillTimer(nullptr, id);
    }
    playback_.Stop();
    if (core_) {
      FinishConferenceRecording();
      linphone_core_set_user_data(core_, nullptr);
      if (callbacks_) linphone_core_remove_callbacks(core_, callbacks_);
      linphone_core_stop(core_);
      conference_.reset();
      linphone_core_unref(core_);
      core_ = nullptr;
    }
    if (callbacks_) {
      linphone_core_cbs_unref(callbacks_);
      callbacks_ = nullptr;
    }
    audio_monitor_.Detach();
    logs_.Detach();
    speakers_.Clear();
    speaker_muted_calls_.clear();
    call_outputs_.clear();
    conference_.reset();
    conference_id_.clear();
    last_conference_ = {};
    delete_conference_after_iterate_ = false;
    call_ids_.clear();
    call_accounts_.clear();
    hidden_calls_.clear();
    muted_calls_.clear();
    armed_recordings_.clear();
    dnd_ = false;
    ringer_selected_ = false;
    audio_route_changed_ = false;
    ringtone_.Clear();
    accounts_.Clear();
    recording_directory_.clear();
    ended_calls_.clear();
  }

  std::vector<LinphoneCall*> ActiveCalls() const {
    std::vector<LinphoneCall*> calls;
    if (!core_) return calls;
    for (auto* entry = linphone_core_get_calls(core_); entry; entry = entry->next) {
      auto* call = static_cast<LinphoneCall*>(entry->data);
      if (!TerminalCall(linphone_call_get_state(call)) && !hidden_calls_.count(call)) {
        calls.push_back(call);
      }
    }
    return calls;
  }

  LinphoneCall* CurrentCall() const {
    const auto calls = ActiveCalls();
    if (calls.empty()) return nullptr;
    auto* current = linphone_core_get_current_call(core_);
    return std::find(calls.begin(), calls.end(), current) != calls.end()
               ? current : calls.front();
  }

  std::string CallId(LinphoneCall* call) {
    const auto found = call_ids_.find(call);
    if (found != call_ids_.end()) return found->second;
    auto id = std::to_string(++next_id_);
    call_ids_.emplace(call, id);
    return id;
  }

  LinphoneCall* LookupCall(const std::string& id) {
    for (auto* call : ActiveCalls()) {
      if (CallId(call) == id) return call;
    }
    return nullptr;
  }

  LinphoneCall* RequireCall(const flutter::MethodCall<EncodableValue>& args,
                           MethodResult& result) {
    const auto* id = GetString(args, "callId");
    auto* call = id ? LookupCall(*id) : nullptr;
    if (!call) result.Error("CALL_NOT_FOUND", "The managed call is no longer active.");
    return call;
  }

  EncodableMap CallValue(LinphoneCall* call) {
    EncodableMap value{
        {EncodableValue("id"), EncodableValue(CallId(call))},
        {EncodableValue("direction"), EncodableValue(
            linphone_call_get_dir(call) == LinphoneCallIncoming ? "incoming" : "outgoing")},
        {EncodableValue("startedAtMs"), EncodableValue(CallStartedAtMs(call))},
        {EncodableValue("durationMs"), EncodableValue(CallDurationMs(call))},
    };
    AddRemoteIdentity(value, call);
    AddAccountId(value, call);
    return value;
  }

  // Call once per call, when it reaches End or Error.
  void KeepEndedCall(LinphoneCall* call) {
    EncodableMap value = CallValue(call);
    const auto details = ReadCallDetails(call);
    SetOptional(value, "outcome", details.outcome);
    SetResult(value, details.result);
    const auto armed = armed_recordings_.find(call);
    if (armed != armed_recordings_.end() && armed->second.started) {
      value[EncodableValue("recordFilePath")] = EncodableValue(armed->second.path);
    }
    ended_calls_.emplace_back(std::move(value));
    if (ended_calls_.size() > kMaxEndedCalls) ended_calls_.pop_front();
  }

  void TakeEndedCalls(MethodResult& result) {
    EncodableList calls(ended_calls_.begin(), ended_calls_.end());
    ended_calls_.clear();
    result.Success(EncodableValue(std::move(calls)));
  }

  void SetCallSpeakerMute(LinphoneCall* call, bool muted) {
    if (muted) speaker_muted_calls_.insert(call);
    else speaker_muted_calls_.erase(call);
    linphone_call_set_speaker_muted(call, muted ? TRUE : FALSE);
  }

  bool IsSpeakerMuted(LinphoneCall* call) const {
    return speaker_muted_calls_.count(call) != 0 || linphone_call_get_speaker_muted(call) != 0;
  }

  void GetCalls(MethodResult& result) {
    EncodableList calls;
    for (auto* call : ActiveCalls()) {
      const char* state = CallState(linphone_call_get_state(call));
      EncodableMap item = CallValue(call);
      item.emplace(EncodableValue("state"), EncodableValue(state ? state : "Unknown"));
      // The SDK also mutes a call itself, such as one that replaces a muted call.
      item.emplace(EncodableValue("microphoneMuted"),
                   EncodableValue(muted_calls_.count(call) != 0 ||
                                  linphone_call_get_microphone_muted(call) != 0));
      item.emplace(EncodableValue("speakerMuted"), EncodableValue(IsSpeakerMuted(call)));
      const auto armed = armed_recordings_.find(call);
      if (armed != armed_recordings_.end()) {
        item.emplace(EncodableValue("recordFilePath"), EncodableValue(armed->second.path));
      }
      AddDetails(item, ReadCallDetails(call));
      if (conference_ && linphone_call_get_conference(call) == conference_.get()) {
        item.emplace(EncodableValue("conferenceId"), EncodableValue(conference_id_));
      }
      calls.emplace_back(std::move(item));
    }
    result.Success(EncodableValue(calls));
  }

  // The account named by the accountId argument. Answers with an error.
  SipAccountEntry* RequireAccount(const flutter::MethodCall<EncodableValue>& args,
                                  MethodResult& result) {
    const auto* id = GetString(args, "accountId");
    if (!id) {
      result.Error("INVALID_ARGUMENT", "Provide an accountId.");
      return nullptr;
    }
    auto* entry = accounts_.Find(std::string_view(*id));
    if (!entry) result.Error("NOT_FOUND", "This SIP account does not exist.");
    return entry;
  }

  // Without an accountId, every account.
  void RefreshRegistration(const flutter::MethodCall<EncodableValue>& args,
                           MethodResult& result) {
    const SipAccountEntry* only = nullptr;
    if (HasArgument(args, "accountId")) {
      only = RequireAccount(args, result);
      if (!only) return;
    }
    bool refreshed = false;
    for (const auto& entry : accounts_.entries) {
      if (entry.remove_at || (only && only != &entry)) continue;
      linphone_account_refresh_register(entry.account);
      refreshed = true;
    }
    if (!refreshed) {
      result.Error("NOT_REGISTERED", "Register a SIP account first.");
      return;
    }
    result.Success();
  }

  void GetAccounts(MethodResult& result) {
    EncodableList rows;
    for (const auto& entry : accounts_.entries) {
      const char* state = RegistrationState(linphone_account_get_state(entry.account));
      EncodableMap row{
          {EncodableValue("id"), EncodableValue(entry.id)},
          {EncodableValue("identity"), EncodableValue(entry.identity_uri())},
          {EncodableValue("state"), EncodableValue(state ? state : "None")},
      };
      SetResult(row, ReadSipResult(linphone_account_get_error_info(entry.account)));
      rows.emplace_back(std::move(row));
    }
    result.Success(EncodableValue(std::move(rows)));
  }

  // Settings can come before an account, so they start the Core as well.
  void GetAudioCodecs(MethodResult& result) {
    if (!Start(result)) return;
    EncodableList rows;
    for (const auto& codec : linphone_sdk_flutter::ReadAudioCodecs(core_)) {
      rows.emplace_back(EncodableMap{
          {EncodableValue("id"), EncodableValue(codec.id)},
          {EncodableValue("name"), EncodableValue(codec.name)},
          {EncodableValue("clockRateHz"), EncodableValue(codec.clock_rate_hz)},
          {EncodableValue("channels"), EncodableValue(codec.channels)},
          {EncodableValue("enabled"), EncodableValue(codec.enabled)},
      });
    }
    result.Success(EncodableValue(rows));
  }

  void SetAudioCodecs(const flutter::MethodCall<EncodableValue>& args,
                      MethodResult& result) {
    const auto* value = FindArgument(args, "codecIds");
    const auto* ids = value ? std::get_if<EncodableList>(value) : nullptr;
    std::vector<std::string> selected;
    if (ids) {
      for (const auto& entry : *ids) {
        // An empty name never matches a codec.
        const auto* id = std::get_if<std::string>(&entry);
        selected.push_back(id ? *id : std::string());
      }
    }
    if (!selected.empty() && !Start(result)) return;
    if (selected.empty() || !linphone_sdk_flutter::SelectAudioCodecs(core_, selected)) {
      result.Error("INVALID_ARGUMENT", "Choose distinct codec IDs from getAudioCodecs.");
      return;
    }
    result.Success();
  }

  static std::optional<TurnServer> TurnArgument(const flutter::MethodCall<EncodableValue>& args) {
    const auto* host = GetString(args, "turnHost");
    const auto* username = GetString(args, "turnUsername");
    const auto* password = GetString(args, "turnPassword");
    const auto* transport = GetString(args, "turnTransport");
    const auto port = GetInteger(args, "turnPort");
    if (!host || !IsTurnHost(*host) || !username || !IsOneLine(*username) || !password ||
        !transport || (*transport != "udp" && *transport != "tcp" && *transport != "tls") || !port ||
        *port < 1 || *port > 65535) {
      return std::nullopt;
    }
    return TurnServer{*host, static_cast<int>(*port), *username, *password, *transport};
  }

  void SetNatPolicy(const flutter::MethodCall<EncodableValue>& args,
                    MethodResult& result) {
    const auto* value = FindArgument(args, "iceEnabled");
    const auto* ice = value ? std::get_if<bool>(value) : nullptr;
    const auto* stun = GetString(args, "stunServer");
    if (!ice || (HasArgument(args, "stunServer") && !stun)) {
      result.Error("INVALID_ARGUMENT", "Provide iceEnabled and an optional STUN server.");
      return;
    }
    std::optional<TurnServer> turn;
    if (HasArgument(args, "turnHost") || HasArgument(args, "turnPort") ||
        HasArgument(args, "turnUsername") || HasArgument(args, "turnPassword") ||
        HasArgument(args, "turnTransport")) {
      turn = TurnArgument(args);
      if (!turn || !*ice || HasArgument(args, "stunServer")) {
        result.Error("INVALID_ARGUMENT",
                     "A TURN server needs ICE, a host, a port, a login and a transport, "
                     "and replaces the STUN server.");
        return;
      }
    }
    if (!Start(result)) return;
    if (!linphone_sdk_flutter::SetNatPolicy(core_, stun ? stun->c_str() : nullptr, *ice,
                                            turn ? &*turn : nullptr)) {
      result.Error("SDK_ERROR", "Could not prepare the NAT policy.");
      return;
    }
    result.Success();
  }

  void SetMicrophoneGain(const flutter::MethodCall<EncodableValue>& args,
                         MethodResult& result) {
    const auto* value = FindArgument(args, "decibels");
    const auto* decibels = value ? std::get_if<double>(value) : nullptr;
    if (!decibels || !std::isfinite(static_cast<float>(*decibels))) {
      result.Error("INVALID_ARGUMENT", "Provide a finite gain in decibels.");
      return;
    }
    if (!Start(result)) return;
    linphone_sdk_flutter::SetMicrophoneGain(core_, conference_.get(),
                                            static_cast<float>(*decibels));
    result.Success();
  }

  void SetSpeakerGain(const flutter::MethodCall<EncodableValue>& args,
                      MethodResult& result) {
    const auto* value = FindArgument(args, "decibels");
    const auto* decibels = value ? std::get_if<double>(value) : nullptr;
    if (!decibels || !std::isfinite(static_cast<float>(*decibels))) {
      result.Error("INVALID_ARGUMENT", "Provide a finite gain in decibels.");
      return;
    }
    if (!Start(result)) return;
    linphone_sdk_flutter::SetSpeakerGain(core_, conference_.get(), static_cast<float>(*decibels));
    result.Success();
  }

  void SetLogLevel(const flutter::MethodCall<EncodableValue>& args, MethodResult& result) {
    std::optional<linphone_sdk_flutter::LogLevel> level;
    if (HasArgument(args, "level")) {
      const auto* name = GetString(args, "level");
      if (name) level = linphone_sdk_flutter::ParseLogLevel(*name);
      if (!level) {
        result.Error("INVALID_ARGUMENT", "The level must be error, warning, info or debug.");
        return;
      }
    }
    // Before the Core starts this also covers its start.
    if (level) logs_.Attach();
    logs_.SetLevel(level);
    result.Success();
  }

  void SetMediaEncryption(const flutter::MethodCall<EncodableValue>& args,
                          MethodResult& result) {
    const auto* name = GetString(args, "encryption");
    const auto* flag = FindArgument(args, "mandatory");
    const auto* mandatory = flag ? std::get_if<bool>(flag) : nullptr;
    const std::string encryption = name ? *name : std::string();
    LinphoneMediaEncryption value = LinphoneMediaEncryptionNone;
    if (encryption == "srtp") value = LinphoneMediaEncryptionSRTP;
    else if (encryption == "dtlsSrtp") value = LinphoneMediaEncryptionDTLS;
    const bool known = value != LinphoneMediaEncryptionNone || encryption == "none";
    if (!known || !mandatory || (value == LinphoneMediaEncryptionNone && *mandatory)) {
      result.Error("INVALID_ARGUMENT",
                   "Choose none, srtp or dtlsSrtp; only an encryption can be mandatory.");
      return;
    }
    if (!Start(result)) return;
    if ((value == LinphoneMediaEncryptionDTLS && !PrepareCertificates()) ||
        !linphone_sdk_flutter::SetMediaEncryption(core_, value, *mandatory)) {
      result.Error("UNSUPPORTED", "This SDK does not support that media encryption.");
      return;
    }
    result.Success();
  }

  // The SDK keeps the DTLS certificate and its key in a directory, and turns
  // DTLS off without a word when that directory is missing, as on a computer
  // that never had Linphone.
  bool PrepareCertificates() {
    std::error_code error;
    const char* current = linphone_core_get_user_certificates_path(core_);
    if (current && std::filesystem::is_directory(std::filesystem::path(current), error)) return true;
    std::wstring buffer(32768, L'\0');
    const auto size = static_cast<DWORD>(buffer.size());
    const DWORD count = GetEnvironmentVariableW(L"LOCALAPPDATA", buffer.data(), size);
    if (count == 0 || count >= size) return false;
    buffer.resize(count);
    const auto own = std::filesystem::path(buffer) / L"linphone_sdk_flutter" / L"certificates";
    std::filesystem::create_directories(own, error);
    if (error) return false;
    const auto sdk_path = SdkPath(own);
    if (!sdk_path) return false;
    linphone_core_set_user_certificates_path(core_, sdk_path->c_str());
    return true;
  }

  void SetDtmfMode(const flutter::MethodCall<EncodableValue>& args, MethodResult& result) {
    const auto* mode = GetString(args, "mode");
    if (!mode || (*mode != "rfc4733" && *mode != "sipInfo")) {
      result.Error("INVALID_ARGUMENT", "The mode must be rfc4733 or sipInfo.");
      return;
    }
    if (!Start(result)) return;
    linphone_sdk_flutter::SetDtmfInfo(core_, *mode == "sipInfo");
    result.Success();
  }

  void SetAudioProcessing(const flutter::MethodCall<EncodableValue>& args,
                          MethodResult& result) {
    std::optional<bool> values[3];
    const char* const keys[3] = {"echoCancellation", "noiseSuppression", "automaticGain"};
    bool any = false;
    for (int i = 0; i < 3; ++i) {
      if (!HasArgument(args, keys[i])) continue;
      const auto* value = std::get_if<bool>(FindArgument(args, keys[i]));
      if (!value) {
        result.Error("INVALID_ARGUMENT", "The audio processing settings are booleans.");
        return;
      }
      values[i] = *value;
      any = true;
    }
    if (!any) {
      result.Error("INVALID_ARGUMENT", "Choose at least one audio processing setting.");
      return;
    }
    if (!Start(result)) return;
    if (!linphone_sdk_flutter::SetAudioProcessing(core_, values[0], values[1], values[2])) {
      result.Error("UNSUPPORTED", "This SDK has no noise suppression filter.");
      return;
    }
    result.Success();
  }

  void SetTlsPolicy(const flutter::MethodCall<EncodableValue>& args, MethodResult& result) {
    const auto* flag = FindArgument(args, "verifyServer");
    const auto* verify = flag ? std::get_if<bool>(flag) : nullptr;
    std::string root_ca;
    bool valid = verify != nullptr;
    if (HasArgument(args, "rootCertificatesPath")) {
      const auto* path = GetString(args, "rootCertificatesPath");
      std::error_code error;
      const auto file = path ? PathFromUtf8(*path) : std::filesystem::path();
      const auto sdk_path = path && file.is_absolute() &&
                                    std::filesystem::is_regular_file(file, error) &&
                                    std::ifstream(file, std::ios::binary)
                                ? SdkPath(file)
                                : std::nullopt;
      if (sdk_path) root_ca = *sdk_path;
      else valid = false;
    }
    if (!valid) {
      result.Error("INVALID_ARGUMENT",
                   "Provide verifyServer and, optionally, an absolute path to a PEM file that "
                   "the system code page can hold.");
      return;
    }
    if (!Start(result)) return;
    linphone_sdk_flutter::SetTlsPolicy(core_, root_ca.empty() ? default_root_ca_ : root_ca, *verify);
    result.Success();
  }

  void SetRingtone(const flutter::MethodCall<EncodableValue>& args,
                   MethodResult& result) {
    std::optional<WavFile> file;
    if (HasArgument(args, "filePath")) {
      file = PlayableWav(GetString(args, "filePath"));
      if (!file) {
        result.Error("INVALID_RINGTONE",
                     "Use an absolute path to a 16-bit PCM .wav file that the system code "
                     "page can hold.");
        return;
      }
    }
    if (!Start(result)) return;
    ringtone_.Select(file ? file->sdk_path : std::string());
    ringtone_.Apply(core_, dnd_);
    result.Success();
  }

  void SetRingerDevice(const flutter::MethodCall<EncodableValue>& args,
                       MethodResult& result) {
    const auto* id = GetString(args, "deviceId");
    if (!id) {
      result.Error("INVALID_ARGUMENT", "Provide a deviceId.");
      return;
    }
    if (!Start(result)) return;
    if (!linphone_sdk_flutter::SetRingerDevice(core_, *id)) {
      result.Error("AUDIO_DEVICE_UNAVAILABLE", "The selected audio device is unavailable.");
      return;
    }
    ringer_selected_ = true;
    result.Success();
  }

  void SetUserAgent(const flutter::MethodCall<EncodableValue>& args,
                    MethodResult& result) {
    const auto* name = GetString(args, "name");
    const auto* version = GetString(args, "version");
    if (!name || !version || !IsUserAgentToken(*name) || !IsUserAgentToken(*version)) {
      result.Error("INVALID_ARGUMENT", "Provide a name and a version without spaces.");
      return;
    }
    if (!Start(result)) return;
    linphone_core_set_user_agent(core_, name->c_str(), version->c_str());
    result.Success();
  }

  void StartPlayback(const flutter::MethodCall<EncodableValue>& args,
                     MethodResult& result) {
    // A value that is not an integer counts as negative.
    const int64_t start_ms =
        HasArgument(args, "startMs") ? GetInteger(args, "startMs").value_or(-1) : 0;
    std::optional<int64_t> end_ms;
    if (HasArgument(args, "endMs")) end_ms = GetInteger(args, "endMs").value_or(-1);
    if (start_ms < 0 || (end_ms && *end_ms <= start_ms)) {
      result.Error("INVALID_ARGUMENT", "The start must not be negative or after the end.");
      return;
    }
    const auto file = PlayableWav(GetString(args, "filePath"));
    if (!file) {
      result.Error("PLAYBACK_FILE_ERROR",
                   "Use an absolute path to a 16-bit PCM .wav file that the system code "
                   "page can hold.");
      return;
    }
    if (CurrentCall()) {
      result.Error("CALL_ACTIVE", "End the current call first.");
      return;
    }
    if (!Start(result)) return;
    switch (playback_.Start(core_, file->sdk_path.c_str(), file->sample_rate, start_ms,
                            end_ms)) {
      case FilePlayback::Result::kStarted:
        result.Success();
        return;
      case FilePlayback::Result::kInvalidRange:
        result.Error("INVALID_ARGUMENT", "The start is after the end of the file.");
        return;
      case FilePlayback::Result::kFailed:
        result.Error("PLAYBACK_FILE_ERROR", "The SDK could not play this file.");
        return;
    }
  }

  // register and addAccount. Only register answers without the account ID.
  void AddAccount(const flutter::MethodCall<EncodableValue>& call,
                  MethodResult& result, bool from_register) {
    if (from_register && accounts_.Registered()) {
      result.Error("ACCOUNT_EXISTS", "Unregister the current account first.");
      return;
    }
    const auto* identity_uri = GetString(call, "identity");
    const auto* registrar_uri = GetString(call, "registrar");
    const auto* username = GetString(call, "username");
    const auto* password = GetString(call, "password");
    const auto* transport_value = GetString(call, "transport");
    if (!identity_uri || !registrar_uri || !username || !password ||
        !transport_value) {
      result.Error("INVALID_ARGUMENT", "SIP account fields are required.");
      return;
    }
    const auto transport = ParseTransport(*transport_value);
    if (!transport) {
      result.Error("INVALID_ARGUMENT", "Choose UDP, TCP, or TLS.");
      return;
    }
    const auto* display_value = FindArgument(call, "displayName");
    if (HasArgument(call, "displayName") && !std::get_if<std::string>(display_value)) {
      result.Error("INVALID_ARGUMENT", "The display name must be a string.");
      return;
    }
    const auto expiry = GetInteger(call, "expirySeconds");
    if (HasArgument(call, "expirySeconds") && (!expiry || *expiry < 1 || *expiry > INT32_MAX)) {
      result.Error("INVALID_ARGUMENT", "The registration expiry must be at least one second.");
      return;
    }
    const auto* proxy_uri = GetString(call, "outboundProxy");
    if (HasArgument(call, "outboundProxy") && (!proxy_uri || !IsProxyUri(*proxy_uri))) {
      result.Error("INVALID_ARGUMENT", "The outbound proxy must be a SIP or SIPS URI.");
      return;
    }
    const auto headers = HeadersArgument(call);
    if (!headers) {
      result.Error("INVALID_ARGUMENT", kBadHeaders);
      return;
    }
    if (!Start(result)) return;
    auto identity = ParseAddress(*identity_uri, true);
    auto registrar = ParseAddress(*registrar_uri, false);
    if (!identity || !registrar ||
        ((linphone_address_get_secure(registrar.get()) ||
          linphone_address_get_secure(identity.get())) &&
         *transport != LinphoneTransportTls) ||
        linphone_address_set_transport(registrar.get(), *transport) != 0) {
      result.Error("INVALID_ARGUMENT", "Invalid SIP identity or registrar.");
      return;
    }
    Address proxy(proxy_uri ? linphone_factory_create_address(linphone_factory_get(),
                                                              proxy_uri->c_str())
                            : nullptr,
                  linphone_address_unref);
    // The account's transport applies unless the proxy names its own, so that
    // a TLS account does not send its REGISTER over UDP.
    if (proxy_uri &&
        (!proxy || (!linphone_address_get_secure(proxy.get()) &&
                    linphone_sdk_flutter::FindIgnoreCase(*proxy_uri, ";transport=") ==
                        std::string_view::npos &&
                    linphone_address_set_transport(proxy.get(), *transport) != 0) ||
         (*transport != LinphoneTransportTls && linphone_address_get_secure(proxy.get())) ||
         (*transport == LinphoneTransportTls && !linphone_address_get_secure(proxy.get()) &&
          linphone_address_get_transport(proxy.get()) != LinphoneTransportTls))) {
      result.Error("INVALID_ARGUMENT", "The SDK rejected the outbound proxy.");
      return;
    }
    if (const auto* existing = accounts_.Find(identity.get())) {
      if (existing->remove_at) {
        result.Error("UNREGISTER_PENDING", "The previous account is still unregistering.");
      } else {
        result.Error("ACCOUNT_EXISTS", "This SIP identity has an account already.");
      }
      return;
    }
    // The SDK quotes and escapes it.
    if (const auto* name = GetString(call, "displayName")) {
      linphone_address_set_display_name(identity.get(), name->c_str());
    }
    AccountParams params(linphone_core_create_account_params(core_),
                         linphone_account_params_unref);
    if (!params ||
        linphone_account_params_set_identity_address(params.get(),
                                                    identity.get()) != 0 ||
        linphone_account_params_set_server_address(params.get(),
                                                  registrar.get()) != 0) {
      result.Error("SDK_REJECTED", "Could not prepare the SIP account.");
      return;
    }
    if (expiry) {
      linphone_account_params_set_expires(params.get(), static_cast<int>(*expiry));
    }
    linphone_account_params_set_push_notification_allowed(params.get(), FALSE);
    linphone_account_params_set_remote_push_notification_allowed(params.get(),
                                                               FALSE);
    linphone_account_params_enable_register(params.get(), TRUE);

    const std::string id = "account-" + std::to_string(++next_id_);
    if (!accounts_.Add(core_, params.get(), identity.get(), username->c_str(),
                       password->c_str(), id, from_register,
                       AccountRouting{proxy.get(), *headers})) {
      result.Error("SDK_REJECTED", "Could not add the SIP account.");
      return;
    }
    if (from_register) result.Success();
    else result.Success(EncodableValue(id));
  }

  // Removes the account at once, or starts to unregister it. removeAccount asks
  // for a last event. Returns false after it has answered with an error.
  bool Retire(SipAccountEntry& entry, MethodResult& result, bool last_event) {
    if (entry.remove_at) return true;
    const auto state = linphone_account_get_state(entry.account);
    if (state == LinphoneRegistrationNone ||
        state == LinphoneRegistrationCleared ||
        state == LinphoneRegistrationFailed) {
      if (last_event) {
        EmitRegistration(entry, state == LinphoneRegistrationCleared
                                    ? state : LinphoneRegistrationNone);
      }
      accounts_.Remove(core_, entry.account);
      return true;
    }
    // Retain auth until the native unregister operation reaches a final state
    // or the local timeout expires. Do not synthesize a successful Cleared.
    entry.remove_at = NowUs() + kUnregisterTimeoutUs;
    entry.last_event_due = last_event;
    // With a REGISTER unanswered, Tick does this after the answer.
    if (!entry.StopRegistering()) {
      entry.remove_at.reset();
      result.Error("SDK_REJECTED", "Could not disable SIP registration.");
      return false;
    }
    return true;
  }

  void Unregister(MethodResult& result) {
    auto* entry = accounts_.Registered();
    // Calls of the other accounts stay.
    for (auto* call : ActiveCalls()) {
      const auto* id = AccountId(call);
      if (!id || (entry && *id == entry->id)) {
        result.Error("CALL_ACTIVE", "End the current call before unregistering.");
        return;
      }
    }
    if (!entry || Retire(*entry, result, false)) result.Success();
  }

  void RemoveAccount(const flutter::MethodCall<EncodableValue>& args,
                     MethodResult& result) {
    auto* entry = RequireAccount(args, result);
    if (!entry) return;
    if (entry->remove_at) {
      result.Success();
      return;
    }
    for (auto* call : ActiveCalls()) {
      const auto* id = AccountId(call);
      if (id && *id == entry->id) {
        result.Error("ACCOUNT_IN_USE", "End the calls of this account first.");
        return;
      }
    }
    if (Retire(*entry, result, true)) result.Success();
  }

  CallParams AudioParams(LinphoneCall* call) {
    CallParams params(linphone_core_create_call_params(core_, call),
                      linphone_call_params_unref);
    if (params) linphone_call_params_enable_video(params.get(), FALSE);
    return params;
  }

  // Arms the call with a new file in the recording directory. Does nothing when
  // there is none or it is not usable now: a call never fails because of
  // recording.
  void ArmFromDirectory(LinphoneCallParams* params, std::optional<std::string>& armed) const {
    if (recording_directory_.empty() || !IsRecordingDirectory(recording_directory_)) return;
    std::random_device random;
    std::wstring name = L"call";
    for (int part = 0; part < 4; ++part) name += L"-" + std::to_wstring(random());
    const auto file = recording_directory_ / (name + L".wav");
    const std::string path = PathUtf8(file);
    const auto sdk_path = SdkPath(file);
    if (!sdk_path || !FreshRecordingPath(path)) return;
    armed = path;
    linphone_call_params_set_record_file(params, sdk_path->c_str());
  }

  void SetRecordingDirectory(const flutter::MethodCall<EncodableValue>& args,
                             MethodResult& result) {
    std::filesystem::path directory;
    if (HasArgument(args, "directoryPath")) {
      const auto* path = GetString(args, "directoryPath");
      if (path) directory = PathFromUtf8(*path).lexically_normal();
      if (!path || !IsRecordingDirectory(directory)) {
        result.Error("RECORDING_PATH_INVALID",
                     "Use an absolute path to a writable local folder that the system "
                     "code page can hold.");
        return;
      }
    }
    recording_directory_ = std::move(directory);
    result.Success();
  }

  void SetIncomingCallTimeout(const flutter::MethodCall<EncodableValue>& args,
                              MethodResult& result) {
    const auto seconds = GetInteger(args, "seconds");
    if (!seconds || *seconds < 1 || *seconds > INT32_MAX) {
      result.Error("INVALID_ARGUMENT", "Provide a timeout of at least one second.");
      return;
    }
    if (!Start(result)) return;
    linphone_core_set_inc_timeout(core_, static_cast<int>(*seconds));
    result.Success();
  }

  void SetCallMicrophoneMuted(LinphoneCall* call,
                              const flutter::MethodCall<EncodableValue>& args,
                              MethodResult& result) {
    const auto* value = FindArgument(args, "muted");
    const auto* muted = value ? std::get_if<bool>(value) : nullptr;
    if (!muted) {
      result.Error("INVALID_ARGUMENT", "Provide a boolean muted value.");
      return;
    }
    if (linphone_call_get_conference(call)) {
      result.Error("CALL_WRONG_STATE", "Mute a conference with setConferenceMicrophoneMuted.");
      return;
    }
    if (*muted) muted_calls_.insert(call);
    else muted_calls_.erase(call);
    linphone_call_set_microphone_muted(call, *muted);
    result.Success();
  }

  void SetCallSpeakerMuted(LinphoneCall* call,
                           const flutter::MethodCall<EncodableValue>& args,
                           MethodResult& result) {
    const auto* value = FindArgument(args, "muted");
    const auto* muted = value ? std::get_if<bool>(value) : nullptr;
    if (!muted) {
      result.Error("INVALID_ARGUMENT", "Provide a boolean muted value.");
      return;
    }
    if (linphone_call_get_conference(call)) {
      result.Error("CALL_WRONG_STATE", "A conference leg cannot be silenced on its own.");
      return;
    }
    SetCallSpeakerMute(call, *muted);
    result.Success();
  }

  // A header of the last SIP message of the other side, such as its INVITE or
  // answer. Answers null when it is not there.
  void GetCallHeader(LinphoneCall* call, const flutter::MethodCall<EncodableValue>& args,
                     MethodResult& result) {
    const auto* name = GetString(args, "name");
    if (!name || !IsHeaderName(*name)) {
      result.Error("INVALID_ARGUMENT", "Provide a header name.");
      return;
    }
    const auto* params = linphone_call_get_remote_params(call);
    const char* value =
        params ? linphone_call_params_get_custom_header(params, name->c_str()) : nullptr;
    if (value) result.Success(EncodableValue(CleanUtf8(value)));
    else result.Success();
  }

  bool PrepareRecording(const flutter::MethodCall<EncodableValue>& args,
                        LinphoneCallParams* params,
                        std::optional<std::string>& armed,
                        MethodResult& result) {
    const auto* value = FindArgument(args, "recordFilePath");
    if (!value || std::holds_alternative<std::monostate>(*value)) {
      ArmFromDirectory(params, armed);
      return true;
    }
    const auto* path = GetString(args, "recordFilePath");
    if (!path || !FreshRecordingPath(*path) ||
        std::any_of(armed_recordings_.begin(), armed_recordings_.end(),
                    [&](const auto& item) { return item.second.path == *path; })) {
      result.Error("RECORDING_PATH_INVALID",
                   "Choose a new absolute WAV file in an existing local directory.");
      return false;
    }
    const auto sdk_path = SdkPath(PathFromUtf8(*path));
    if (!sdk_path) {
      result.Error("RECORDING_PATH_INVALID", kUnsupportedPath);
      return false;
    }
    armed = *path;
    linphone_call_params_set_record_file(params, sdk_path->c_str());
    return true;
  }

  void Dial(const flutter::MethodCall<EncodableValue>& call,
            MethodResult& result, bool want_id = false) {
    const SipAccountEntry* account = nullptr;
    if (HasArgument(call, "accountId")) {
      account = RequireAccount(call, result);
      if (!account) return;
    } else {
      bool several = false;
      account = accounts_.Only(&several);
      if (several) {
        result.Error("ACCOUNT_REQUIRED", "Choose the account to call from.");
        return;
      }
    }
    if (!account || account->remove_at ||
        linphone_account_get_state(account->account) != LinphoneRegistrationOk) {
      result.Error("NOT_REGISTERED", "Wait for SIP registration to succeed.");
      return;
    }
    const auto active = ActiveCalls();
    if ((!want_id && !active.empty()) || active.size() >= kMaxCalls) {
      result.Error("CALL_ACTIVE", "End another call before dialing.");
      return;
    }
    const auto* uri = GetString(call, "uri");
    if (!uri) {
      result.Error("INVALID_ARGUMENT", "A destination SIP URI is required.");
      return;
    }
    auto address = ParseAddress(*uri, true);
    if (!address) {
      result.Error("INVALID_ARGUMENT", "Invalid destination SIP URI.");
      return;
    }
    const auto headers = HeadersArgument(call);
    if (!headers) {
      result.Error("INVALID_ARGUMENT", kBadHeaders);
      return;
    }
    auto params = AudioParams(nullptr);
    std::optional<std::string> armed;
    if (!params) {
      result.Error("SDK_REJECTED", "Liblinphone could not prepare call parameters.");
      return;
    }
    if (!PrepareRecording(call, params.get(), armed, result)) return;
    linphone_call_params_set_account(params.get(), account->account);
    for (const auto& [name, value] : *headers) {
      linphone_call_params_add_custom_header(params.get(), name.c_str(), value.c_str());
    }
    auto* native = linphone_core_invite_address_with_params(core_, address.get(),
                                                          params.get());
    if (!native) {
      result.Error("SDK_REJECTED", "Liblinphone could not start the call.");
      return;
    }
    if (armed) armed_recordings_[native] = {*armed, false, false};
    if (want_id) result.Success(EncodableValue(CallId(native)));
    else result.Success();
  }

  void Answer(LinphoneCall* call,
              const flutter::MethodCall<EncodableValue>& args,
              MethodResult& result) {
    if (!IsRingingIncomingCall(linphone_call_get_state(call))) {
      result.Error("CALL_NOT_RINGING", "There is no ringing call.");
      return;
    }
    auto params = AudioParams(call);
    std::optional<std::string> armed;
    if (!params) {
      result.Error("SDK_REJECTED", "Liblinphone could not prepare call parameters.");
      return;
    }
    if (!PrepareRecording(args, params.get(), armed, result)) return;
    // Muted while it rang: answering must not open the microphone.
    if (muted_calls_.count(call)) linphone_call_params_enable_mic(params.get(), FALSE);
    if (linphone_call_accept_with_params(call, params.get()) != 0) {
      result.Error("SDK_REJECTED", "Liblinphone could not answer the call.");
      return;
    }
    if (armed) armed_recordings_[call] = {*armed, false, false};
    if (ringer_selected_ && !call_outputs_.count(call) && !TerminalCall(linphone_call_get_state(call))) {
      linphone_sdk_flutter::UseDefaultOutputDevice(core_, call);
    }
    result.Success();
  }

  void CallCommand(const std::string& method,
                   const flutter::MethodCall<EncodableValue>& args,
                   MethodResult& result) {
    auto* call = RequireCall(args, result);
    if (!call) return;
    if (method == "answerCall") return Answer(call, args, result);
    if (method == "setCallMicrophoneMuted") return SetCallMicrophoneMuted(call, args, result);
    if (method == "setCallSpeakerMuted") return SetCallSpeakerMuted(call, args, result);
    if (method == "getCallHeader") return GetCallHeader(call, args, result);
    if (method == "startRecording" || method == "stopRecording") {
      return RecordingCommand(method, call, args, result);
    }
    const auto state = linphone_call_get_state(call);
    int status = -1;
    if (method == "rejectCall") {
      if (!IsRingingIncomingCall(state)) {
        result.Error("CALL_NOT_RINGING", "Only an incoming ringing call can be rejected.");
        return;
      }
      const auto* reason = GetString(args, "reason");
      const bool busy = reason && *reason == "busy";
      if (FindArgument(args, "reason") && !busy && (!reason || *reason != "declined")) {
        result.Error("INVALID_ARGUMENT", "The reason must be declined or busy.");
        return;
      }
      status = linphone_call_decline(call, busy ? LinphoneReasonBusy : LinphoneReasonDeclined);
    } else if (method == "hangUpCall") {
      status = linphone_call_terminate(call);
    } else if (method == "holdCall") {
      if (state != LinphoneCallStateStreamsRunning || linphone_call_get_conference(call)) {
        result.Error("CALL_WRONG_STATE", "Only a standalone active call can be held.");
        return;
      }
      status = linphone_call_pause(call);
    } else if (method == "resumeCall") {
      if (state != LinphoneCallStatePaused || linphone_call_get_conference(call)) {
        result.Error("CALL_WRONG_STATE", "Only a locally held standalone call can be resumed.");
        return;
      }
      status = linphone_call_resume(call);
    } else if (method == "sendDtmf") {
      const auto* tone = GetString(args, "tone");
      if (!tone || tone->size() != 1 ||
          std::string_view("0123456789*#ABCD").find((*tone)[0]) == std::string_view::npos) {
        result.Error("INVALID_ARGUMENT", "Use one DTMF character: 0-9, *, #, or A-D.");
        return;
      }
      if (state != LinphoneCallStateStreamsRunning) {
        result.Error("CALL_WRONG_STATE", "DTMF requires running call media.");
        return;
      }
      status = linphone_call_send_dtmf(call, (*tone)[0]);
    } else if (method == "transferCall" || method == "transferCallToCall") {
      if (!ReadyConferenceLeg(call)) {
        result.Error("CALL_WRONG_STATE", "Only a standalone established call can be transferred.");
        return;
      }
      if (method == "transferCall") {
        const auto* uri = GetString(args, "uri");
        auto address = uri ? ParseAddress(*uri, true)
                           : Address(nullptr, linphone_address_unref);
        if (!address) {
          result.Error("INVALID_ARGUMENT", "A destination SIP URI is required.");
          return;
        }
        status = linphone_call_transfer_to(call, address.get());
      } else {
        const auto* target_id = GetString(args, "targetCallId");
        auto* target = target_id ? LookupCall(*target_id) : nullptr;
        if (!target || target == call || !ReadyConferenceLeg(target)) {
          result.Error("CALL_WRONG_STATE", "Choose a distinct established standalone target call.");
          return;
        }
        status = linphone_call_transfer_to_another(call, target);
      }
    }
    if (status == 0) result.Success();
    else result.Error("SDK_REJECTED", "Liblinphone rejected the call operation.");
  }

  void RecordingCommand(const std::string& method, LinphoneCall* call,
                        const flutter::MethodCall<EncodableValue>& args,
                        MethodResult& result) {
    auto armed = armed_recordings_.find(call);
    const auto id = CallId(call);
    if (armed == armed_recordings_.end()) {
      result.Error("RECORDING_NOT_ARMED", "Set a WAV path when dialing or answering.");
      return;
    }
    if (method == "startRecording") {
      const auto* path = GetString(args, "filePath");
      if (!path || *path != armed->second.path) {
        result.Error("RECORDING_NOT_ARMED", "Use the same WAV path supplied before media.");
        return;
      }
      if (armed->second.started || !FreshRecordingPath(*path)) {
        result.Error("RECORDING_PATH_INVALID", "This single-use recording destination is not fresh.");
        return;
      }
      if (linphone_call_get_state(call) != LinphoneCallStateStreamsRunning ||
          linphone_call_get_conference(call)) {
        result.Error("CALL_WRONG_STATE", "Recording requires running standalone call media.");
        return;
      }
      linphone_call_start_recording(call);
      if (!CallIsRecording(call)) {
        result.Error("SDK_REJECTED", "Liblinphone did not enter recording state.");
        return;
      }
      armed->second.started = true;
      armed->second.active = true;
      Emit("recording", "Started", "callId", id);
    } else {
      if (!armed->second.active || !CallIsRecording(call)) {
        result.Error("RECORDING_NOT_ACTIVE", "There is no active call recording.");
        return;
      }
      linphone_call_stop_recording(call);
      if (CallIsRecording(call)) {
        result.Error("SDK_REJECTED", "Liblinphone did not stop recording.");
        return;
      }
      armed->second.active = false;
      if (!HasRecordedAudio(armed->second.path)) {
        Emit("recording", "Failed", "callId", id);
        result.Error("RECORDING_FILE_INVALID", "No WAV audio data was written.");
        return;
      }
      Emit("recording", "Stopped", "callId", id);
    }
    result.Success();
  }

  bool ReadyConferenceLeg(LinphoneCall* call) {
    return MixableCall(linphone_call_get_state(call)) &&
           !linphone_call_get_conference(call) && !CallIsRecording(call);
  }

  void CreateConference(const flutter::MethodCall<EncodableValue>& args,
                        MethodResult& result) {
    if (conference_) {
      result.Error("CONFERENCE_EXISTS", "End the current conference first.");
      return;
    }
    const auto* value = FindArgument(args, "callIds");
    const auto* ids = value ? std::get_if<EncodableList>(value) : nullptr;
    if (!ids || ids->size() < 2 || ids->size() > kMaxCalls) {
      result.Error("INVALID_ARGUMENT", "Choose at least two distinct call IDs.");
      return;
    }
    std::vector<CallRef> legs;
    for (const auto& entry : *ids) {
      const auto* id = std::get_if<std::string>(&entry);
      auto* call = id ? LookupCall(*id) : nullptr;
      if (!call || !ReadyConferenceLeg(call) ||
          std::any_of(legs.begin(), legs.end(), [&](const auto& leg) {
            return leg.get() == call || HasSameRemote(leg.get(), call);
          })) {
        result.Error("CALL_WRONG_STATE",
                     "Choose established standalone calls to distinct SIP participants, with no recording.");
        return;
      }
      legs.emplace_back(linphone_call_ref(call), linphone_call_unref);
    }
    if (JoiningInterruptsRecording(core_)) {
      result.Error("RECORDING_ACTIVE", "Stop recording the current call before merging.");
      return;
    }
    audio_monitor_.Prepare();
    conference_.reset(CreateLocalConference(core_));
    if (!conference_) {
      result.Error("SDK_REJECTED", "Liblinphone could not create a local conference.");
      return;
    }
    conference_id_ = std::to_string(++next_id_);
    std::vector<LinphoneCall*> selected;
    for (const auto& leg : legs) selected.push_back(leg.get());
    if (!MergeCalls(conference_.get(), selected)) {
      // Keep the ID of a mixer that still has calls visible to the app.
      if (!ReadLocalConference(core_, conference_.get()).calls.empty()) {
        audio_monitor_.Commit(conference_id_);
        ReportConference("RollbackFailed");
      }
      result.Error("SDK_REJECTED", "Liblinphone could not merge all selected calls.");
      return;
    }
    for (auto* leg : selected) {  // The conference rules now.
      muted_calls_.erase(leg);
      SetCallSpeakerMute(leg, false);  // A leg that resumed on the way may have kept it.
    }
    audio_monitor_.Commit(conference_id_);
    SyncConference();
    result.Success(EncodableValue(conference_id_));
  }

  void StartConferenceRecording(const flutter::MethodCall<EncodableValue>& args,
                                MethodResult& result) {
    if (!conference_recording_.empty()) {
      result.Error("RECORDING_ACTIVE", "This conference is already being recorded.");
      return;
    }
    const auto* path = GetString(args, "filePath");
    if (!path || !FreshRecordingPath(*path) ||
        std::any_of(armed_recordings_.begin(), armed_recordings_.end(),
                    [&](const auto& entry) { return entry.second.path == *path; })) {
      result.Error("RECORDING_PATH_INVALID", "Use a fresh absolute WAV path in an existing folder.");
      return;
    }
    const auto sdk_path = SdkPath(PathFromUtf8(*path));
    if (!sdk_path) {
      result.Error("RECORDING_PATH_INVALID", kUnsupportedPath);
      return;
    }
    if (!StartConferenceRecorder(conference_.get(), sdk_path->c_str())) {
      Emit("recording", "Failed", "conferenceId", conference_id_);
      result.Error("SDK_REJECTED", "Liblinphone did not enter recording state.");
      return;
    }
    conference_recording_ = *path;
    Emit("recording", "Started", "conferenceId", conference_id_);
    result.Success();
  }

  void ConferenceCommand(const std::string& method,
                         const flutter::MethodCall<EncodableValue>& args,
                         MethodResult& result) {
    const auto* id = GetString(args, "conferenceId");
    if (!conference_ || !id || *id != conference_id_ ||
        delete_conference_after_iterate_) {
      result.Error("CONFERENCE_NOT_FOUND", "The managed conference is not active.");
      return;
    }
    auto* conference = conference_.get();
    if (method != "endConference" && method != "removeConferenceCall" &&
        linphone_conference_get_state(conference) != LinphoneConferenceStateCreated) {
      result.Error("CONFERENCE_WRONG_STATE", "The managed conference is not active.");
      return;
    }
    if (method == "startConferenceRecording") {
      StartConferenceRecording(args, result);
      return;
    }
    if (method == "stopConferenceRecording") {
      if (conference_recording_.empty()) {
        result.Error("RECORDING_NOT_ACTIVE", "There is no active conference recording.");
      } else if (!FinishConferenceRecording()) {
        result.Error("RECORDING_FILE_INVALID", "No WAV audio data was written.");
      } else {
        result.Success();
      }
      return;
    }
    bool accepted = false;
    if (method == "endConference") {
      FinishConferenceRecording();
      MonitorAudio(ReadLocalConference(core_, conference), true);
      accepted = linphone_conference_terminate(conference) == 0;
    } else if (method == "setConferenceMicrophoneMuted") {
      const auto* value = FindArgument(args, "muted");
      const auto* muted = value ? std::get_if<bool>(value) : nullptr;
      if (!muted) {
        result.Error("INVALID_ARGUMENT", "Provide a boolean muted value.");
        return;
      }
      accepted = SetMixerMicrophoneMuted(conference, *muted);
    } else if (method == "leaveConference") {
      accepted = LeaveLocalMixer(conference);
    } else if (method == "rejoinConference") {
      if (!linphone_conference_is_in(conference) && JoiningInterruptsRecording(core_)) {
        result.Error("RECORDING_ACTIVE", "Stop recording the current call before rejoining.");
        return;
      }
      accepted = JoinLocalMixer(conference);
    } else {
      auto* call = RequireCall(args, result);
      if (!call) return;
      if (method == "addConferenceCall") {
        if (!ReadyConferenceLeg(call) || ConferenceHasRemote(core_, conference, call)) {
          result.Error("CALL_WRONG_STATE", "Choose a new established standalone participant with no recording.");
          return;
        }
        if (JoiningInterruptsRecording(core_)) {
          result.Error("RECORDING_ACTIVE", "Stop recording the current call before merging.");
          return;
        }
        CallRef leg(linphone_call_ref(call), linphone_call_unref);
        accepted = AddConferenceCall(conference, leg.get());
        // The SDK joins the local user for a running leg but not for a held
        // one. The snapshot shows it when another call blocks the audio.
        if (accepted) {
          JoinLocalMixer(conference);
          // As in MergeCalls: the conference's microphone rules from here on.
          muted_calls_.erase(call);
          linphone_call_set_microphone_muted(call, FALSE);
          SetCallSpeakerMute(call, false);
        }
      } else {
        if (linphone_call_get_conference(call) != conference) {
          result.Error("CALL_NOT_IN_CONFERENCE", "The call is not part of this conference.");
          return;
        }
        accepted = RemoveConferenceCall(conference, call);
      }
    }
    SyncConference();
    if (accepted) result.Success();
    else result.Error("SDK_REJECTED", "Liblinphone rejected the conference operation.");
  }

  void AudioDevices(const std::string& method,
                    const flutter::MethodCall<EncodableValue>& args,
                    MethodResult& result) {
    if (!core_) {
      result.Error("CORE_NOT_ACTIVE", "Register a managed SIP account before choosing devices.");
      return;
    }
    // With a callId only that call changes.
    LinphoneCall* only = nullptr;
    if (method == "setAudioDevices" && HasArgument(args, "callId")) {
      only = RequireCall(args, result);
      if (!only) return;
      if (linphone_call_get_conference(only)) {
        result.Error("CALL_WRONG_STATE", "A conference leg has no audio device of its own.");
        return;
      }
    }
    std::unique_ptr<bctbx_list_t, decltype(&FreeAudioDevices)> devices(
        linphone_core_get_extended_audio_devices(core_), FreeAudioDevices);
    EncodableList entries;
    const auto* input_id = GetString(args, "inputId");
    const auto* output_id = GetString(args, "outputId");
    LinphoneAudioDevice* input = nullptr;
    LinphoneAudioDevice* output = nullptr;
    for (auto* entry = devices.get(); entry; entry = entry->next) {
      auto* device = static_cast<LinphoneAudioDevice*>(entry->data);
      const char* id = linphone_audio_device_get_id(device);
      const char* name = linphone_audio_device_get_device_name(device);
      if (!id) continue;
      const bool record = linphone_audio_device_has_capability(
          device, LinphoneAudioDeviceCapabilityRecord) != 0;
      const bool play = linphone_audio_device_has_capability(
          device, LinphoneAudioDeviceCapabilityPlay) != 0;
      if (input_id && *input_id == id && record) input = device;
      if (output_id && *output_id == id && play) output = device;
      EncodableMap row{
          {EncodableValue("id"), EncodableValue(id)},
          {EncodableValue("name"), EncodableValue(name ? name : id)},
          {EncodableValue("canRecord"), EncodableValue(record)},
          {EncodableValue("canPlay"), EncodableValue(play)},
      };
      SetOptional(row, "type", AudioRouteName(device));
      entries.emplace_back(std::move(row));
    }
    if (method == "getAudioDevices") {
      result.Success(EncodableValue(entries));
      return;
    }
    const auto* raw_input = FindArgument(args, "inputId");
    const auto* raw_output = FindArgument(args, "outputId");
    if ((raw_input && !std::holds_alternative<std::monostate>(*raw_input) && !input) ||
        (raw_output && !std::holds_alternative<std::monostate>(*raw_output) && !output)) {
      result.Error("AUDIO_DEVICE_UNAVAILABLE", "A selected audio device is unavailable.");
      return;
    }
    if (only) {
      if (input) linphone_call_set_input_audio_device(only, input);
      if (output) {
        linphone_call_set_output_audio_device(only, output);
        call_outputs_.insert(only);
      }
      result.Success();
      return;
    }
    if (output) call_outputs_.clear();
    if (input) {
      linphone_core_set_default_input_audio_device(core_, input);
      linphone_core_set_input_audio_device(core_, input);
    }
    if (output) {
      linphone_sdk_flutter::SetOutputDevice(core_, conference_.get(), output, ringer_selected_);
    }
    result.Success();
  }

  void Handle(const flutter::MethodCall<EncodableValue>& call,
              MethodResult& result) {
    const auto& method = call.method_name();
    if (method == "register") {
      AddAccount(call, result, true);
    } else if (method == "addAccount") {
      AddAccount(call, result, false);
    } else if (method == "removeAccount") {
      RemoveAccount(call, result);
    } else if (method == "getAccounts") {
      GetAccounts(result);
    } else if (method == "unregister") {
      Unregister(result);
    } else if (method == "dial") {
      Dial(call, result);
    } else if (method == "getManagedCapabilities") {
      result.Success(EncodableValue(EncodableList{
          EncodableValue("multiCall"), EncodableValue("recording"),
          EncodableValue("doNotDisturb"), EncodableValue("conference"),
          EncodableValue("audioDevices"), EncodableValue("transfer"),
          EncodableValue("conferencePresence"), EncodableValue("conferenceRecording"),
          EncodableValue("conferenceStatistics"), EncodableValue("callDetails"),
          EncodableValue("callStatistics"), EncodableValue("audioCodecs"),
          EncodableValue("natPolicy"), EncodableValue("microphoneGain"),
          EncodableValue("ringtone"), EncodableValue("ringerDevice"),
          EncodableValue("conferenceMicrophone"),
          EncodableValue("conferenceAudioSummary"), EncodableValue("playback"),
          EncodableValue("userAgent"), EncodableValue("registrationRefresh"),
          EncodableValue("multipleAccounts"), EncodableValue("recordingDirectory"),
          EncodableValue("endedCalls"), EncodableValue("accountOptions"),
          EncodableValue("incomingCallTimeout"), EncodableValue("callMicrophone"),
          EncodableValue("conferenceSpeakers"), EncodableValue("audioLevels"),
          EncodableValue("audioFaults"), EncodableValue("logs"),
          EncodableValue("mediaEncryption"), EncodableValue("turn"),
          EncodableValue("accountRouting"), EncodableValue("callHeaders"),
          EncodableValue("audioProcessing"), EncodableValue("callSpeaker"),
          EncodableValue("dtmfMode"), EncodableValue("tlsPolicy"),
          EncodableValue("callAudioDevices"),
      }));
    } else if (method == "getCalls") {
      GetCalls(result);
    } else if (method == "dialCall") {
      Dial(call, result, true);
    } else if (method == "answerCall" || method == "rejectCall" ||
               method == "hangUpCall" || method == "holdCall" ||
               method == "resumeCall" || method == "sendDtmf" ||
               method == "startRecording" || method == "setCallMicrophoneMuted" ||
               method == "stopRecording" || method == "transferCall" ||
               method == "setCallSpeakerMuted" || method == "getCallHeader" ||
               method == "transferCallToCall") {
      CallCommand(method, call, result);
    } else if (method == "setDoNotDisturb") {
      const auto* value = FindArgument(call, "enabled");
      const auto* enabled = value ? std::get_if<bool>(value) : nullptr;
      if (!enabled) {
        result.Error("INVALID_ARGUMENT", "enabled must be a boolean.");
        return;
      }
      dnd_ = *enabled;
      if (core_) ringtone_.Apply(core_, dnd_);
      result.Success();
    } else if (method == "createConference") {
      CreateConference(call, result);
    } else if (method == "addConferenceCall" || method == "removeConferenceCall" ||
               method == "leaveConference" || method == "rejoinConference" ||
               method == "startConferenceRecording" ||
               method == "stopConferenceRecording" ||
               method == "setConferenceMicrophoneMuted" || method == "endConference") {
      ConferenceCommand(method, call, result);
    } else if (method == "getConference") {
      GetConference(result);
    } else if (method == "getConferenceStatistics") {
      GetConferenceStatistics(call, result);
    } else if (method == "getConferenceAudioSummary") {
      GetConferenceAudioSummary(result);
    } else if (method == "getCallStatistics") {
      GetCallStatistics(call, result);
    } else if (method == "getAudioCodecs") {
      GetAudioCodecs(result);
    } else if (method == "setAudioCodecs") {
      SetAudioCodecs(call, result);
    } else if (method == "setNatPolicy") {
      SetNatPolicy(call, result);
    } else if (method == "setMicrophoneGain") {
      SetMicrophoneGain(call, result);
    } else if (method == "setRingtone") {
      SetRingtone(call, result);
    } else if (method == "setRingerDevice") {
      SetRingerDevice(call, result);
    } else if (method == "setUserAgent") {
      SetUserAgent(call, result);
    } else if (method == "refreshRegistration") {
      RefreshRegistration(call, result);
    } else if (method == "setRecordingDirectory") {
      SetRecordingDirectory(call, result);
    } else if (method == "takeEndedCalls") {
      TakeEndedCalls(result);
    } else if (method == "setIncomingCallTimeout") {
      SetIncomingCallTimeout(call, result);
    } else if (method == "setLogLevel") {
      SetLogLevel(call, result);
    } else if (method == "setMediaEncryption") {
      SetMediaEncryption(call, result);
    } else if (method == "setDtmfMode") {
      SetDtmfMode(call, result);
    } else if (method == "setAudioProcessing") {
      SetAudioProcessing(call, result);
    } else if (method == "setSpeakerGain") {
      SetSpeakerGain(call, result);
    } else if (method == "setTlsPolicy") {
      SetTlsPolicy(call, result);
    } else if (method == "startPlayback") {
      StartPlayback(call, result);
    } else if (method == "stopPlayback") {
      playback_.Stop();
      result.Success();
    } else if (method == "isPlaybackActive") {
      result.Success(EncodableValue(playback_.active()));
    } else if (method == "getAudioDevices" || method == "setAudioDevices") {
      AudioDevices(method, call, result);
    } else if (method == "shutdown") {
      Stop();
      result.Success();
    } else if (method == "requestMicrophonePermission") {
      // Desktop Win32 does not use a Flutter runtime permission dialog.
      // Windows privacy settings can still disable the microphone.
      result.Success(EncodableValue(true));
    } else if (method == "answer" || method == "hangUp" || method == "mute") {
      if (method == "answer") {
        const auto calls = ActiveCalls();
        const auto incoming = std::find_if(calls.begin(), calls.end(), [](const auto* call) {
          return IsRingingIncomingCall(linphone_call_get_state(call));
        });
        if (incoming == calls.end()) {
          result.Error("CALL_NOT_RINGING", "There is no ringing call.");
          return;
        }
        return Answer(*incoming, call, result);
      }
      if (method == "mute") {
        const auto* value = FindArgument(call, "muted");
        const auto* muted = value ? std::get_if<bool>(value) : nullptr;
        if (!muted) {
          result.Error("INVALID_ARGUMENT", "muted must be a boolean.");
          return;
        }
        if (!core_) {
          result.Error("CORE_NOT_ACTIVE", "Register a managed SIP account before muting.");
          return;
        }
        // This is the managed Core microphone switch. Liblinphone applies it
        // to the active local mixer and call legs without one-leg ambiguity.
        linphone_sdk_flutter::SetCoreMicrophoneEnabled(core_, conference_.get(), !*muted);
      } else {
        auto* active = CurrentCall();
        if (!active) {
          result.Error("NO_CALL", "There is no active call.");
          return;
        }
        if (linphone_call_terminate(active) != 0) {
          result.Error("SDK_REJECTED", "Liblinphone could not end the call.");
          return;
        }
      }
      result.Success();
    } else if (method == "startForegroundService" || method == "stopForegroundService" ||
               method == "isForegroundServiceRunning" ||
               method == "requestNotificationPermission" ||
               method == "canUseFullScreenIntent" ||
               method == "openFullScreenIntentSettings") {
      result.Error("UNSUPPORTED", "Only Android has a foreground service.");
    } else {
      result.NotImplemented();
    }
  }

  flutter::MethodChannel<EncodableValue> methods_;
  flutter::EventChannel<EncodableValue> events_;
  std::unique_ptr<flutter::EventSink<EncodableValue>> sink_;
  LinphoneCore* core_ = nullptr;
  LinphoneCoreCbs* callbacks_ = nullptr;
  UINT_PTR timer_ = 0;
  bool iterating_ = false;
  std::uint64_t next_id_ = 0;
  std::map<LinphoneCall*, std::string> call_ids_;
  std::map<LinphoneCall*, std::string> call_accounts_;
  std::set<LinphoneCall*> hidden_calls_;
  // Muted one by one. Without an audio stream, as after an INVITE without SDP,
  // the SDK neither keeps nor reports a call's mute.
  std::set<LinphoneCall*> muted_calls_;
  struct ArmedRecording {
    std::string path;
    bool started;
    bool active;
  };
  std::map<LinphoneCall*, ArmedRecording> armed_recordings_;
  std::filesystem::path recording_directory_;  // Empty: only explicit paths are armed.
  std::deque<EncodableValue> ended_calls_;      // Oldest first.
  bool dnd_ = false;
  bool ringer_selected_ = false;
  bool audio_route_changed_ = false;
  Ringtone ringtone_;
  FilePlayback playback_;
  ConferenceAudioMonitor audio_monitor_;
  ConferenceSpeakers speakers_;
  LogRelay logs_;
  // Calls that are not played here, as with muted_calls_.
  std::set<LinphoneCall*> speaker_muted_calls_;
  // Calls that have an output device of their own.
  std::set<LinphoneCall*> call_outputs_;
  std::string default_root_ca_;  // Restored by setTlsPolicy without a file.
  Conference conference_{nullptr, linphone_conference_unref};
  std::string conference_id_;
  LocalConferenceSnapshot last_conference_;
  std::string conference_recording_;  // Path of the running mixed recording.
  bool delete_conference_after_iterate_ = false;
  SipAccounts accounts_;
};

}  // namespace

void LinphoneSdkFlutterWindowsPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto* windows_registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  windows_registrar->AddPlugin(
      std::make_unique<Plugin>(windows_registrar->messenger()));
}
