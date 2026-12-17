#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <windows.h>

#include "include/linphone_sdk_flutter_windows/linphone_sdk_flutter_windows_plugin_c_api.h"

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <chrono>
#include <filesystem>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <string_view>

#include <linphone/linphonecore.h>

namespace {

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

constexpr UINT kIterateIntervalMs = 20;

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
              if (auto* call = CurrentCall()) {
                Emit("call", CallState(linphone_call_get_state(call)));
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

  static void OnCall(LinphoneCore* core, LinphoneCall*, LinphoneCallState state,
                     const char*) {
    auto* plugin = static_cast<Plugin*>(linphone_core_get_user_data(core));
    if (plugin) plugin->Emit("call", CallState(state));
  }

  void Emit(const char* kind, const char* state) {
    if (!sink_ || !state) return;
    sink_->Success(EncodableValue(EncodableMap{
        {EncodableValue("kind"), EncodableValue(kind)},
        {EncodableValue("state"), EncodableValue(state)},
    }));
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
    linphone_factory_set_top_resources_dir(factory, share->u8string().c_str());
    linphone_factory_set_data_resources_dir(
        factory, (*share / L"linphone").u8string().c_str());
    linphone_factory_set_sound_resources_dir(
        factory, (*share / L"sounds" / L"linphone").u8string().c_str());
    linphone_factory_set_msplugins_dir(
        factory, (share->parent_path() / L"lib" / L"mediastreamer" / L"plugins")
                     .u8string()
                     .c_str());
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
    linphone_core_add_callbacks(core_, callbacks_);
    linphone_core_enable_video_capture(core_, FALSE);
    linphone_core_enable_video_display(core_, FALSE);
    linphone_core_enable_push_notification(core_, FALSE);
    linphone_core_set_max_calls(core_, 1);
    linphone_core_verify_server_certificates(core_, TRUE);
    linphone_core_verify_server_cn(core_, TRUE);

    if (linphone_core_start(core_) != 0) {
      Stop();
      result.Error("SDK_ERROR", "Liblinphone could not start the core.");
      return false;
    }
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
      linphone_core_set_user_data(core_, nullptr);
      if (callbacks_) linphone_core_remove_callbacks(core_, callbacks_);
      linphone_core_stop(core_);
      linphone_core_unref(core_);
      core_ = nullptr;
    }
    if (callbacks_) {
      linphone_core_cbs_unref(callbacks_);
      callbacks_ = nullptr;
    }
    account_.reset();
    auth_.reset();
  }

  LinphoneCall* CurrentCall() const {
    if (!core_) return nullptr;
    for (auto* entry = linphone_core_get_calls(core_); entry;
         entry = entry->next) {
      auto* call = static_cast<LinphoneCall*>(entry->data);
      const auto state = linphone_call_get_state(call);
      if (state != LinphoneCallStateEnd && state != LinphoneCallStateError &&
          state != LinphoneCallStateReleased) {
        return call;
      }
    }
    return nullptr;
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

  void Dial(const flutter::MethodCall<EncodableValue>& call,
            MethodResult& result) {
    if (!account_ || unregister_deadline_ ||
        linphone_account_get_state(account_.get()) != LinphoneRegistrationOk) {
      result.Error("NOT_REGISTERED", "Wait for SIP registration to succeed.");
      return;
    }
    if (CurrentCall()) {
      result.Error("CALL_ACTIVE", "End the current call first.");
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
    if (!params ||
        !linphone_core_invite_address_with_params(core_, address.get(),
                                                params.get())) {
      result.Error("SDK_REJECTED", "Liblinphone could not start the call.");
      return;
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
    } else if (method == "shutdown") {
      Stop();
      result.Success();
    } else if (method == "requestMicrophonePermission") {
      // Desktop Win32 does not use a Flutter runtime permission dialog.
      // Windows privacy settings can still disable the microphone.
      result.Success(EncodableValue(true));
    } else if (method == "answer" || method == "hangUp" || method == "mute") {
      auto* active = CurrentCall();
      if (!active) {
        result.Error("NO_CALL", "There is no active call.");
        return;
      }
      if (method == "answer") {
        if (linphone_call_get_state(active) != LinphoneCallStateIncomingReceived) {
          result.Error("CALL_NOT_RINGING", "There is no ringing call.");
          return;
        }
        auto params = AudioParams(active);
        if (!params || linphone_call_accept_with_params(active, params.get()) != 0) {
          result.Error("SDK_REJECTED", "Liblinphone could not answer the call.");
          return;
        }
      } else if (method == "hangUp") {
        if (linphone_call_terminate(active) != 0) {
          result.Error("SDK_REJECTED", "Liblinphone could not end the call.");
          return;
        }
      } else {
        const auto* value = FindArgument(call, "muted");
        const auto* muted = value ? std::get_if<bool>(value) : nullptr;
        if (!muted) {
          result.Error("INVALID_ARGUMENT", "muted must be a boolean.");
          return;
        }
        linphone_call_set_microphone_muted(active, *muted ? TRUE : FALSE);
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
