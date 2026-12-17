#include "include/linphone_sdk_flutter_linux/linphone_sdk_flutter_linux_plugin.h"

#include "sip_contract.h"

#include <dlfcn.h>

#include <memory>
#include <string_view>

namespace {

constexpr char kMethods[] = "linphone_sdk_flutter/methods";
constexpr char kEvents[] = "linphone_sdk_flutter/events";
constexpr char kSdkVersion[] = "5.5.49";
constexpr guint kIterateIntervalMs = 20;
constexpr gint64 kUnregisterTimeoutUs = 8 * G_USEC_PER_SEC;

template <typename T, void (*Unref)(T*)>
using LinphonePtr = std::unique_ptr<T, decltype(Unref)>;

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
  LinphoneAccount* account = nullptr;
  LinphoneAuthInfo* auth = nullptr;
  guint iterate = 0;
  gint64 unregister_deadline = 0;
  bool listened = false;
  bool replay = false;
  GWeakRef events;

  explicit Session(FlEventChannel* channel) {
    g_weak_ref_init(&events, G_OBJECT(channel));
  }

  ~Session() {
    listened = false;
    Stop();
    g_weak_ref_clear(&events);
  }

  Session(const Session&) = delete;
  Session& operator=(const Session&) = delete;

  void Emit(const char* kind, const char* state) {
    if (!listened || state == nullptr) return;
    g_autoptr(GObject) event_object = G_OBJECT(g_weak_ref_get(&events));
    if (event_object == nullptr) return;
    g_autoptr(FlValue) event = fl_value_new_map();
    fl_value_set_string_take(event, "kind", fl_value_new_string(kind));
    fl_value_set_string_take(event, "state", fl_value_new_string(state));
    fl_event_channel_send(FL_EVENT_CHANNEL(event_object), event, nullptr, nullptr);
  }

  LinphoneCall* ActiveCall() const {
    if (core == nullptr) return nullptr;
    const bctbx_list_t* calls = linphone_core_get_calls(core);
    while (calls != nullptr) {
      auto* call = static_cast<LinphoneCall*>(bctbx_list_get_data(calls));
      const LinphoneCallState state = linphone_call_get_state(call);
      switch (state) {
        case LinphoneCallStateEnd:
        case LinphoneCallStateError:
        case LinphoneCallStateReleased:
          calls = bctbx_list_next(calls);
          continue;
        default:
          return call;
      }
    }
    return nullptr;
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
    if (self == nullptr || changed != self->account) return;
    self->Emit("registration", RegistrationName(state));
    // Do not mutate the account list while inside a native SDK callback.
    if (self->unregister_deadline != 0 &&
        (state == LinphoneRegistrationCleared || state == LinphoneRegistrationFailed)) {
      self->unregister_deadline = g_get_monotonic_time();
    }
  }

  static void OnCall(LinphoneCore* core, LinphoneCall*, LinphoneCallState state,
                     const char*) {
    if (Session* self = Get(core)) self->Emit("call", CallName(state));
  }

  static gboolean Tick(gpointer data) {
    auto* self = static_cast<Session*>(data);
    if (self->replay) {
      self->replay = false;
      if (self->account != nullptr) {
        self->Emit("registration",
                   RegistrationName(linphone_account_get_state(self->account)));
      }
      if (auto* call = self->ActiveCall()) {
        self->Emit("call", CallName(linphone_call_get_state(call)));
      }
    }
    linphone_core_iterate(self->core);
    if (self->unregister_deadline != 0 &&
        g_get_monotonic_time() >= self->unregister_deadline) {
      self->RemoveAccount();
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
            "[storage]\nuri=null\n"),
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
    linphone_core_add_callbacks(core, callbacks);
    linphone_core_set_max_calls(core, 1);
    linphone_core_enable_video_capture(core, FALSE);
    linphone_core_enable_video_display(core, FALSE);
    linphone_core_enable_push_notification(core, FALSE);
    // Use the system trust bundle when available; never disable verification.
    constexpr char kSystemCa[] = "/etc/ssl/certs/ca-certificates.crt";
    if (g_file_test(kSystemCa, G_FILE_TEST_IS_REGULAR)) {
      linphone_core_set_root_ca(core, kSystemCa);
    }
    linphone_core_verify_server_certificates(core, TRUE);
    linphone_core_verify_server_cn(core, TRUE);
    if (linphone_core_start(core) != 0) {
      Stop();
      return false;
    }
    // Flutter GTK delivers platform channel traffic on this same main context.
    // Liblinphone Core is not thread-safe; never iterate it on a worker thread.
    iterate = g_timeout_add(kIterateIntervalMs, Tick, this);
    return true;
  }

  void RemoveAccount() {
    LinphoneAccount* removed = account;
    account = nullptr;
    unregister_deadline = 0;
    if (removed != nullptr) {
      linphone_core_remove_account(core, removed);
      linphone_account_unref(removed);
    }
    if (auth != nullptr) {
      linphone_core_remove_auth_info(core, auth);
      linphone_auth_info_unref(auth);
      auth = nullptr;
    }
  }

  void Stop() {
    if (iterate != 0) {
      g_source_remove(iterate);
      iterate = 0;
    }
    if (core == nullptr) return;
    if (callbacks != nullptr) {
      linphone_core_remove_callbacks(core, callbacks);
      linphone_core_cbs_unref(callbacks);
      callbacks = nullptr;
    }
    // Keep auth in the SDK until Stop so it can gracefully end SIP activity.
    if (linphone_core_get_global_state(core) == LinphoneGlobalOn) {
      linphone_core_stop(core);
    }
    if (account != nullptr) {
      linphone_account_unref(account);
      account = nullptr;
    }
    if (auth != nullptr) {
      linphone_auth_info_unref(auth);
      auth = nullptr;
    }
    linphone_core_unref(core);
    core = nullptr;
    unregister_deadline = 0;
    replay = false;
  }

  void Register(FlMethodCall* call, FlValue* args) {
    if (account != nullptr) {
      Fail(call, "ACCOUNT_EXISTS",
           "Unregister the current SIP account and wait for it to clear first.");
      return;
    }
    if (ActiveCall() != nullptr) {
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

    if (!HasStandaloneSdk()) {
      Fail(call, "SDK_RUNTIME_INVALID", "Use a standalone, non-JNI Liblinphone SDK.");
      return;
    }
    const char* runtime_version = linphone_core_get_version();
    if (runtime_version == nullptr || std::string_view(runtime_version) != kSdkVersion) {
      Fail(call, "SDK_VERSION_MISMATCH", "The Linux plugin requires Liblinphone 5.5.49.");
      return;
    }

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
    if (!Start()) {
      Fail(call, "SDK_ERROR", "Could not start Liblinphone.");
      return;
    }
    LinphonePtr<LinphoneAccountParams, linphone_account_params_unref> params(
        linphone_core_create_account_params(core), linphone_account_params_unref);
    if (!params ||
        linphone_account_params_set_identity_address(params.get(), identity.get()) != 0 ||
        linphone_account_params_set_server_address(params.get(), registrar.get()) != 0) {
      Fail(call, "INVALID_ARGUMENT", "The SDK rejected the SIP account addresses.");
      return;
    }
    linphone_account_params_set_push_notification_allowed(params.get(), FALSE);
    linphone_account_params_set_remote_push_notification_allowed(params.get(), FALSE);
    linphone_account_params_enable_register(params.get(), TRUE);
    account = linphone_core_create_account(core, params.get());
    // The SDK finds credentials using the SIP identity. The optional user ID
    // overrides the digest login for servers where it differs from the URI user.
    const char* digest_user =
        std::string_view(identity_user) == username ? nullptr : username;
    auth = linphone_factory_create_auth_info(
        factory, identity_user, digest_user, password, nullptr, nullptr,
        linphone_address_get_domain(identity.get()));
    if (account == nullptr || auth == nullptr) {
      if (account != nullptr) linphone_account_unref(account);
      if (auth != nullptr) linphone_auth_info_unref(auth);
      account = nullptr;
      auth = nullptr;
      Fail(call, "SDK_ERROR", "Could not prepare Liblinphone account.");
      return;
    }
    linphone_core_add_auth_info(core, auth);
    if (linphone_core_add_account(core, account) != 0) {
      linphone_account_unref(account);
      account = nullptr;
      linphone_core_remove_auth_info(core, auth);
      linphone_auth_info_unref(auth);
      auth = nullptr;
      Fail(call, "SDK_ERROR", "The SDK could not add the SIP account.");
      return;
    }
    linphone_core_set_default_account(core, account);
    Success(call);
  }

  void Unregister(FlMethodCall* call) {
    if (ActiveCall() != nullptr) {
      Fail(call, "CALL_ACTIVE", "End the current call first.");
      return;
    }
    if (account == nullptr || unregister_deadline != 0) {
      Success(call);
      return;
    }
    const auto current = linphone_account_get_state(account);
    if (current == LinphoneRegistrationNone || current == LinphoneRegistrationCleared ||
        current == LinphoneRegistrationFailed) {
      RemoveAccount();
      Success(call);
      return;
    }
    LinphonePtr<LinphoneAccountParams, linphone_account_params_unref> params(
        linphone_account_params_clone(linphone_account_get_params(account)),
        linphone_account_params_unref);
    if (!params) {
      Fail(call, "SDK_ERROR", "Could not prepare to unregister the SIP account.");
      return;
    }
    linphone_account_params_enable_register(params.get(), FALSE);
    unregister_deadline = g_get_monotonic_time() + kUnregisterTimeoutUs;
    if (linphone_account_set_params(account, params.get()) != 0) {
      unregister_deadline = 0;
      Fail(call, "SDK_ERROR", "The SDK did not accept the unregister request.");
      return;
    }
    Success(call);
  }

  void Dial(FlMethodCall* call, FlValue* args) {
    const char* uri = StringArgument(args, "uri");
    if (!IsSipUri(uri)) {
      Fail(call, "INVALID_ARGUMENT", "Destination must be a SIP or SIPS URI.");
      return;
    }
    if (ActiveCall() != nullptr) {
      Fail(call, "CALL_ACTIVE", "End the current call first.");
      return;
    }
    if (account == nullptr || unregister_deadline != 0 ||
        linphone_account_get_state(account) != LinphoneRegistrationOk) {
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
    linphone_call_params_set_account(params.get(), account);
    linphone_call_params_enable_audio(params.get(), TRUE);
    linphone_call_params_enable_video(params.get(), FALSE);
    if (linphone_core_invite_address_with_params(core, address.get(), params.get()) == nullptr) {
      Fail(call, "SDK_ERROR", "The SDK could not start this call.");
      return;
    }
    Success(call);
  }

  void Answer(FlMethodCall* call) {
    LinphoneCall* ringing = ActiveCall();
    if (ringing == nullptr ||
        linphone_call_get_state(ringing) != LinphoneCallStateIncomingReceived) {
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
    if (linphone_call_accept_with_params(ringing, params.get()) != 0) {
      Fail(call, "SDK_ERROR", "The SDK could not answer this call.");
      return;
    }
    Success(call);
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
  if (method == "register") session->Register(call, args);
  else if (method == "unregister") session->Unregister(call);
  else if (method == "dial") session->Dial(call, args);
  else if (method == "answer") session->Answer(call);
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
      linphone_call_set_microphone_muted(current, fl_value_get_bool(muted));
      Success(call);
    }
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
