#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <windows.h>

#include "include/linphone_sdk_flutter_windows/linphone_sdk_flutter_windows_plugin_c_api.h"
#include "cpu_features.h"
#include "incoming_call_policy.h"
#include "local_conference.h"

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <string_view>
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
using Account = LinphonePtr<LinphoneAccount, linphone_account_unref>;
using AuthInfo = LinphonePtr<LinphoneAuthInfo, linphone_auth_info_unref>;
using CallParams = LinphonePtr<LinphoneCallParams, linphone_call_params_unref>;
using CallRef = LinphonePtr<LinphoneCall, linphone_call_unref>;

using Conference = LinphonePtr<LinphoneConference, linphone_conference_unref>;

using linphone_sdk_flutter::AddConferenceCall;
using linphone_sdk_flutter::AudioRouteName;
using linphone_sdk_flutter::ConferenceHasRemote;
using linphone_sdk_flutter::CreateLocalConference;
using linphone_sdk_flutter::HasSameRemote;
using linphone_sdk_flutter::IsRingingIncomingCall;
using linphone_sdk_flutter::JoinLocalMixer;
using linphone_sdk_flutter::JoiningInterruptsRecording;
using linphone_sdk_flutter::LeaveLocalMixer;
using linphone_sdk_flutter::LocalConferenceSnapshot;
using linphone_sdk_flutter::MergeCalls;
using linphone_sdk_flutter::ReadLegStatistics;
using linphone_sdk_flutter::ReadLocalConference;
using linphone_sdk_flutter::StartConferenceRecorder;
using linphone_sdk_flutter::StopConferenceRecorder;
using linphone_sdk_flutter::RemoveConferenceCall;
using linphone_sdk_flutter::ShouldAutoDeclineIncomingCall;

constexpr UINT kIterateIntervalMs = 20;
constexpr int kMaxCalls = 8;

bool TerminalCall(LinphoneCallState state) {
  return state == LinphoneCallStateEnd || state == LinphoneCallStateError ||
         state == LinphoneCallStateReleased;
}

std::string PathUtf8(const std::filesystem::path& path) {
  const auto bytes = path.u8string();
  return {reinterpret_cast<const char*>(bytes.data()), bytes.size()};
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
              if (account_) {
                Emit("registration",
                     RegistrationState(linphone_account_get_state(account_.get())));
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
    if (plugin->delete_conference_after_iterate_) {
      plugin->conference_.reset();
      plugin->conference_id_.clear();
      plugin->delete_conference_after_iterate_ = false;
    }
    plugin->SyncConference();
    if (plugin->remove_account_after_iterate_ ||
        (plugin->unregister_deadline_ &&
         Clock::now() >= *plugin->unregister_deadline_)) {
      plugin->RemoveAccount();
    }
  }

  static void OnRegistration(LinphoneCore* core, LinphoneAccount* account,
                             LinphoneRegistrationState state, const char*) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (!plugin || plugin->account_.get() != account) return;
    plugin->Emit("registration", RegistrationState(state));
    if (plugin->unregister_deadline_ &&
        (state == LinphoneRegistrationCleared ||
         state == LinphoneRegistrationFailed)) {
      plugin->remove_account_after_iterate_ = true;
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
        const auto id = plugin->CallId(call);
        plugin->Emit("call", "DndDeclineFailed", "callId", id, call);
        plugin->Emit("call", CallState(state), "callId", id, call);
      }
      return;
    }
    const auto id = plugin->CallId(call);
    plugin->Emit("call", CallState(state), "callId", id, call);
    if (state == LinphoneCallStateReleased) {
      const auto entry = plugin->armed_recordings_.find(call);
      if (entry != plugin->armed_recordings_.end() && entry->second.active) {
        plugin->Emit("recording", HasRecordedAudio(entry->second.path) ? "Stopped" : "Failed",
                     "callId", id);
      }
      plugin->call_ids_.erase(call);
      plugin->armed_recordings_.erase(call);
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
            const std::string& id = {}, const LinphoneCall* call = nullptr,
            const EncodableValue* snapshot = nullptr) {
    if (!sink_ || !state) return;
    EncodableMap value{
        {EncodableValue("kind"), EncodableValue(kind)},
        {EncodableValue("state"), EncodableValue(state)},
    };
    if (id_key) value.emplace(EncodableValue(id_key), EncodableValue(id));
    if (call) {
      AddRemoteIdentity(value, call);
      if (conference_ && linphone_call_get_conference(call) == conference_.get()) {
        value.emplace(EncodableValue("conferenceId"), EncodableValue(conference_id_));
      }
    }
    if (snapshot) value.emplace(EncodableValue("conference"), *snapshot);
    sink_->Success(EncodableValue(value));
  }

  EncodableValue ConferenceValue(const LocalConferenceSnapshot& snapshot) {
    const char* state = ConferenceState(snapshot.state);
    EncodableList calls;
    for (auto* call : snapshot.calls) calls.emplace_back(CallId(call));
    return EncodableValue(EncodableMap{
        {EncodableValue("id"), EncodableValue(conference_id_)},
        {EncodableValue("state"), EncodableValue(state ? state : "Unknown")},
        {EncodableValue("joined"), EncodableValue(snapshot.joined)},
        {EncodableValue("callIds"), EncodableValue(calls)},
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

  // `event` can name a failed operation that leaves the native conference
  // state as it is; otherwise the event carries that state.
  void ReportConference(const char* event = nullptr) {
    if (!core_ || !conference_) return;
    last_conference_ = ReadLocalConference(core_, conference_.get());
    if (last_conference_.state != LinphoneConferenceStateCreated) FinishConferenceRecording();
    const auto value = ConferenceValue(last_conference_);
    Emit("conference", event ? event : ConferenceState(last_conference_.state),
         "conferenceId", conference_id_, nullptr, &value);
  }

  // Reports membership and joined changes, which have no SDK state callback.
  void SyncConference() {
    if (core_ && conference_ && !delete_conference_after_iterate_ &&
        !(ReadLocalConference(core_, conference_.get()) == last_conference_)) {
      ReportConference();
    }
  }

  void GetConference(MethodResult& result) {
    if (!core_ || !conference_ || delete_conference_after_iterate_) {
      result.Success();
      return;
    }
    result.Success(ConferenceValue(ReadLocalConference(core_, conference_.get())));
  }

  // Leaves out every value that the SDK has not measured.
  void GetConferenceStatistics(const flutter::MethodCall<EncodableValue>& args,
                               MethodResult& result) {
    const auto* id = GetString(args, "conferenceId");
    if (!core_ || !conference_ || !id || *id != conference_id_ ||
        delete_conference_after_iterate_) {
      result.Error("CONFERENCE_NOT_FOUND", "The managed conference is not active.");
      return;
    }
    const auto set = [](EncodableMap& map, const char* key, const auto& value) {
      if (value) map[EncodableValue(key)] = EncodableValue(*value);
    };
    const auto set_text = [](EncodableMap& map, const char* key, const char* value) {
      if (value && *value) map[EncodableValue(key)] = EncodableValue(value);
    };
    const auto snapshot = ReadLocalConference(core_, conference_.get());
    EncodableList legs;
    for (auto* call : snapshot.calls) {
      const auto leg = ReadLegStatistics(call);
      EncodableMap entry{{EncodableValue("callId"), EncodableValue(CallId(call))}};
      set_text(entry, "codec", leg.codec.c_str());
      set(entry, "clockRateHz", leg.clock_rate_hz);
      set(entry, "packetsSent", leg.packets_sent);
      set(entry, "packetsReceived", leg.packets_received);
      set(entry, "packetsLost", leg.packets_lost);
      set(entry, "packetsLate", leg.packets_late);
      set(entry, "lossPercent", leg.loss_percent);
      set(entry, "latePercent", leg.late_percent);
      set(entry, "remoteLossPercent", leg.remote_loss_percent);
      set(entry, "roundTripMs", leg.round_trip_ms);
      set(entry, "jitterBufferMs", leg.jitter_buffer_ms);
      set(entry, "receiveKbps", leg.receive_kbps);
      set(entry, "sendKbps", leg.send_kbps);
      legs.emplace_back(std::move(entry));
    }
    EncodableMap value{
        {EncodableValue("conferenceId"), EncodableValue(conference_id_)},
        {EncodableValue("joined"), EncodableValue(snapshot.joined)},
        {EncodableValue("echoCancellationEnabled"),
         EncodableValue(linphone_core_echo_cancellation_enabled(core_) != 0)},
        {EncodableValue("legs"), EncodableValue(std::move(legs))},
    };
    set_text(value, "echoCancellerFilter", linphone_sdk_flutter::MixerEchoCanceller(core_));
    set_text(value, "inputRoute",
             AudioRouteName(linphone_conference_get_input_audio_device(conference_.get())));
    set_text(value, "outputRoute",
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
    linphone_core_add_callbacks(core_, callbacks_);
    linphone_core_enable_video_capture(core_, FALSE);
    linphone_core_enable_video_display(core_, FALSE);
    linphone_core_enable_push_notification(core_, FALSE);
    linphone_core_set_max_calls(core_, kMaxCalls);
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

    if (linphone_core_start(core_) != 0) {
      Stop();
      result.Error("SDK_ERROR", "Liblinphone could not start the core.");
      return false;
    }
    SetRinging();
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
    unregister_deadline_.reset();
    remove_account_after_iterate_ = false;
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
    conference_.reset();
    conference_id_.clear();
    last_conference_ = {};
    delete_conference_after_iterate_ = false;
    call_ids_.clear();
    hidden_calls_.clear();
    armed_recordings_.clear();
    dnd_ = false;
    saved_ring_.reset();
    account_.reset();
    auth_.reset();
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

  void GetCalls(MethodResult& result) {
    EncodableList calls;
    for (auto* call : ActiveCalls()) {
      const char* state = CallState(linphone_call_get_state(call));
      EncodableMap item{
          {EncodableValue("id"), EncodableValue(CallId(call))},
          {EncodableValue("state"), EncodableValue(state ? state : "Unknown")},
          {EncodableValue("direction"), EncodableValue(
              linphone_call_get_dir(call) == LinphoneCallIncoming
                  ? "incoming" : "outgoing")},
      };
      AddRemoteIdentity(item, call);
      if (conference_ && linphone_call_get_conference(call) == conference_.get()) {
        item.emplace(EncodableValue("conferenceId"), EncodableValue(conference_id_));
      }
      calls.emplace_back(std::move(item));
    }
    result.Success(EncodableValue(calls));
  }

  void SetRinging() {
    if (!core_) return;
    if (dnd_) {
      if (const auto* ring = linphone_core_get_ring(core_)) saved_ring_ = ring;
      linphone_core_enable_native_ringing(core_, FALSE);
      linphone_core_set_ring(core_, nullptr);
    } else if (saved_ring_) {
      linphone_core_set_ring(core_, saved_ring_->c_str());
      saved_ring_.reset();
    }
  }

  void Register(const flutter::MethodCall<EncodableValue>& call,
                MethodResult& result) {
    if (account_) {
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
    linphone_account_params_set_push_notification_allowed(params.get(), FALSE);
    linphone_account_params_set_remote_push_notification_allowed(params.get(),
                                                               FALSE);
    linphone_account_params_enable_register(params.get(), TRUE);

    const char* sip_user = linphone_address_get_username(identity.get());
    // Liblinphone finds auth by the From URI user; Digest can use a
    // separate login for that SIP identity.
    const char* digest_user = *username == sip_user ? nullptr : username->c_str();
    auth_.reset(linphone_factory_create_auth_info(
        linphone_factory_get(), sip_user, digest_user, password->c_str(),
        nullptr, nullptr, linphone_address_get_domain(identity.get())));
    account_.reset(linphone_core_create_account(core_, params.get()));
    if (!auth_ || !account_) {
      auth_.reset();
      account_.reset();
      result.Error("SDK_REJECTED", "Could not create the SIP account.");
      return;
    }
    linphone_core_add_auth_info(core_, auth_.get());
    if (linphone_core_add_account(core_, account_.get()) != 0) {
      linphone_core_remove_auth_info(core_, auth_.get());
      account_.reset();
      auth_.reset();
      result.Error("SDK_REJECTED", "Could not add the SIP account.");
      return;
    }
    linphone_core_set_default_account(core_, account_.get());
    result.Success();
  }

  void Unregister(MethodResult& result) {
    if (CurrentCall()) {
      result.Error("CALL_ACTIVE", "End the current call before unregistering.");
      return;
    }
    if (!account_ || unregister_deadline_) {
      result.Success();
      return;
    }
    const auto state = linphone_account_get_state(account_.get());
    if (state == LinphoneRegistrationNone ||
        state == LinphoneRegistrationCleared ||
        state == LinphoneRegistrationFailed) {
      RemoveAccount();
      result.Success();
      return;
    }
    AccountParams params(
        linphone_account_params_clone(linphone_account_get_params(account_.get())),
        linphone_account_params_unref);
    if (!params) {
      result.Error("SDK_REJECTED", "Could not update the SIP account.");
      return;
    }
    // Retain auth until the native unregister operation reaches a final state
    // or the local timeout expires. Do not synthesize a successful Cleared.
    unregister_deadline_ = Clock::now() + std::chrono::seconds(8);
    linphone_account_params_enable_register(params.get(), FALSE);
    if (linphone_account_set_params(account_.get(), params.get()) != 0) {
      unregister_deadline_.reset();
      remove_account_after_iterate_ = false;
      result.Error("SDK_REJECTED", "Could not disable SIP registration.");
      return;
    }
    result.Success();
  }

  void RemoveAccount() {
    unregister_deadline_.reset();
    remove_account_after_iterate_ = false;
    if (!core_ || !account_) return;
    auto account = std::move(account_);
    linphone_core_remove_account(core_, account.get());
    if (auth_) linphone_core_remove_auth_info(core_, auth_.get());
    auth_.reset();
  }

  CallParams AudioParams(LinphoneCall* call) {
    CallParams params(linphone_core_create_call_params(core_, call),
                      linphone_call_params_unref);
    if (params) linphone_call_params_enable_video(params.get(), FALSE);
    return params;
  }

  bool PrepareRecording(const flutter::MethodCall<EncodableValue>& args,
                        LinphoneCallParams* params,
                        std::optional<std::string>& armed,
                        MethodResult& result) {
    const auto* value = FindArgument(args, "recordFilePath");
    if (!value || std::holds_alternative<std::monostate>(*value)) return true;
    const auto* path = GetString(args, "recordFilePath");
    if (!path || !FreshRecordingPath(*path) ||
        std::any_of(armed_recordings_.begin(), armed_recordings_.end(),
                    [&](const auto& item) { return item.second.path == *path; })) {
      result.Error("RECORDING_PATH_INVALID",
                   "Choose a new absolute WAV file in an existing local directory.");
      return false;
    }
    armed = *path;
    linphone_call_params_set_record_file(params, path->c_str());
    return true;
  }

  void Dial(const flutter::MethodCall<EncodableValue>& call,
            MethodResult& result, bool want_id = false) {
    if (!account_ || unregister_deadline_ ||
        linphone_account_get_state(account_.get()) != LinphoneRegistrationOk) {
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
    auto params = AudioParams(nullptr);
    std::optional<std::string> armed;
    if (!params) {
      result.Error("SDK_REJECTED", "Liblinphone could not prepare call parameters.");
      return;
    }
    if (!PrepareRecording(call, params.get(), armed, result)) return;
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
    if (linphone_call_accept_with_params(call, params.get()) != 0) {
      result.Error("SDK_REJECTED", "Liblinphone could not answer the call.");
      return;
    }
    if (armed) armed_recordings_[call] = {*armed, false, false};
    result.Success();
  }

  void CallCommand(const std::string& method,
                   const flutter::MethodCall<EncodableValue>& args,
                   MethodResult& result) {
    auto* call = RequireCall(args, result);
    if (!call) return;
    if (method == "answerCall") return Answer(call, args, result);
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
      status = linphone_call_decline(call, LinphoneReasonDeclined);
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
        ReportConference("RollbackFailed");
      }
      result.Error("SDK_REJECTED", "Liblinphone could not merge all selected calls.");
      return;
    }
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
    if (!StartConferenceRecorder(conference_.get(), path->c_str())) {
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
      accepted = linphone_conference_terminate(conference) == 0;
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
        if (accepted) JoinLocalMixer(conference);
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
      entries.emplace_back(EncodableMap{
          {EncodableValue("id"), EncodableValue(id)},
          {EncodableValue("name"), EncodableValue(name ? name : id)},
          {EncodableValue("canRecord"), EncodableValue(record)},
          {EncodableValue("canPlay"), EncodableValue(play)},
      });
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
    if (input) {
      linphone_core_set_default_input_audio_device(core_, input);
      linphone_core_set_input_audio_device(core_, input);
    }
    if (output) {
      linphone_core_set_default_output_audio_device(core_, output);
      linphone_core_set_output_audio_device(core_, output);
    }
    result.Success();
  }

  void Handle(const flutter::MethodCall<EncodableValue>& call,
              MethodResult& result) {
    const auto& method = call.method_name();
    if (method == "register") {
      Register(call, result);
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
          EncodableValue("conferenceStatistics"),
      }));
    } else if (method == "getCalls") {
      GetCalls(result);
    } else if (method == "dialCall") {
      Dial(call, result, true);
    } else if (method == "answerCall" || method == "rejectCall" ||
               method == "hangUpCall" || method == "holdCall" ||
               method == "resumeCall" || method == "sendDtmf" ||
               method == "startRecording" ||
               method == "stopRecording" || method == "transferCall" ||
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
      SetRinging();
      result.Success();
    } else if (method == "createConference") {
      CreateConference(call, result);
    } else if (method == "addConferenceCall" || method == "removeConferenceCall" ||
               method == "leaveConference" || method == "rejoinConference" ||
               method == "startConferenceRecording" ||
               method == "stopConferenceRecording" || method == "endConference") {
      ConferenceCommand(method, call, result);
    } else if (method == "getConference") {
      GetConference(result);
    } else if (method == "getConferenceStatistics") {
      GetConferenceStatistics(call, result);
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
        linphone_core_enable_mic(core_, *muted ? FALSE : TRUE);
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
  bool remove_account_after_iterate_ = false;
  std::optional<Clock::time_point> unregister_deadline_;
  std::uint64_t next_id_ = 0;
  std::map<LinphoneCall*, std::string> call_ids_;
  std::set<LinphoneCall*> hidden_calls_;
  struct ArmedRecording {
    std::string path;
    bool started;
    bool active;
  };
  std::map<LinphoneCall*, ArmedRecording> armed_recordings_;
  bool dnd_ = false;
  std::optional<std::string> saved_ring_;
  Conference conference_{nullptr, linphone_conference_unref};
  std::string conference_id_;
  LocalConferenceSnapshot last_conference_;
  std::string conference_recording_;  // Path of the running mixed recording.
  bool delete_conference_after_iterate_ = false;
  Account account_{nullptr, linphone_account_unref};
  AuthInfo auth_{nullptr, linphone_auth_info_unref};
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
