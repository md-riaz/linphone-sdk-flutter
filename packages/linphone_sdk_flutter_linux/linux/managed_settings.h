#ifndef LINPHONE_SDK_FLUTTER_MANAGED_SETTINGS_H_
#define LINPHONE_SDK_FLUTTER_MANAGED_SETTINGS_H_

#include <bctoolbox/list.h>
#include <linphone/core.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <istream>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "local_conference.h"

// Core settings and file playback shared by the Linux and Windows
// adapters. Keep both copies identical. Call only on the thread that iterates
// the Core.
namespace linphone_sdk_flutter {

// Call before the Core starts. With the default `rls`, two swapped first packets
// after a stream (re)start raise the jitter buffer to its 500 ms limit (seen
// with 5.5.49), and the mixer then drops about half a second of speech.
inline void UseBasicJitterBuffer(LinphoneCore* core) {
  linphone_config_set_string(linphone_core_get_config(core), "rtp", "jitter_buffer_algorithm",
                             "basic");
}

struct AudioCodec {
  std::string id;  // name/clockRate/channels
  std::string name;
  int clock_rate_hz = 0;
  int channels = 0;
  bool enabled = false;
};

using PayloadTypes = std::unique_ptr<bctbx_list_t, void (*)(bctbx_list_t*)>;

inline PayloadTypes AudioPayloadTypes(LinphoneCore* core) {
  return {linphone_core_get_audio_payload_types(core), [](bctbx_list_t* types) {
            bctbx_list_free_with_data(types, [](void* type) {
              linphone_payload_type_unref(static_cast<LinphonePayloadType*>(type));
            });
          }};
}

inline AudioCodec ReadAudioCodec(const LinphonePayloadType* type) {
  AudioCodec codec;
  const char* name = linphone_payload_type_get_mime_type(type);
  codec.name = name ? name : "";
  codec.clock_rate_hz = linphone_payload_type_get_clock_rate(type);
  codec.channels = linphone_payload_type_get_channels(type);
  codec.enabled = linphone_payload_type_enabled(type) != 0;
  codec.id = codec.name + "/" + std::to_string(codec.clock_rate_hz) + "/" +
             std::to_string(codec.channels);
  return codec;
}

// In the SDK's priority order.
inline std::vector<AudioCodec> ReadAudioCodecs(LinphoneCore* core) {
  std::vector<AudioCodec> codecs;
  const auto types = AudioPayloadTypes(core);
  for (const auto* entry = types.get(); entry; entry = entry->next) {
    codecs.push_back(ReadAudioCodec(static_cast<LinphonePayloadType*>(entry->data)));
  }
  return codecs;
}

// Changes nothing and returns false for an empty, unknown or repeated ID.
inline bool SelectAudioCodecs(LinphoneCore* core, const std::vector<std::string>& ids) {
  const auto types = AudioPayloadTypes(core);
  std::vector<LinphonePayloadType*> selected;
  for (const auto& id : ids) {
    LinphonePayloadType* found = nullptr;
    for (const auto* entry = types.get(); entry && !found; entry = entry->next) {
      auto* type = static_cast<LinphonePayloadType*>(entry->data);
      if (ReadAudioCodec(type).id == id) found = type;
    }
    if (!found || std::find(selected.begin(), selected.end(), found) != selected.end()) return false;
    selected.push_back(found);
  }
  if (selected.empty()) return false;
  bctbx_list_t* order = nullptr;
  for (auto* type : selected) order = bctbx_list_append(order, type);
  // The SDK moves these to the front and keeps the others behind them.
  linphone_core_set_audio_payload_types(core, order);
  bctbx_list_free(order);
  for (const auto* entry = types.get(); entry; entry = entry->next) {
    auto* type = static_cast<LinphonePayloadType*>(entry->data);
    const bool enable = std::find(selected.begin(), selected.end(), type) != selected.end();
    linphone_payload_type_enable(type, enable ? TRUE : FALSE);
  }
  return true;
}

struct TurnServer {
  std::string host;
  int port = 3478;
  std::string username, password;
  std::string transport;  // udp, tcp or tls.
};

// Marks the TURN credential among the SDK's own. No SIP server challenges with
// this realm.
constexpr char kTurnRealm[] = "linphone_sdk_flutter turn";

inline void RemoveTurnCredentials(LinphoneCore* core) {
  std::vector<const LinphoneAuthInfo*> matches;
  for (const auto* node = linphone_core_get_auth_info_list(core); node; node = bctbx_list_next(node)) {
    const auto* auth = static_cast<const LinphoneAuthInfo*>(bctbx_list_get_data(node));
    const char* realm = linphone_auth_info_get_realm(auth);
    if (realm && std::strcmp(realm, kTurnRealm) == 0) matches.push_back(auth);
  }
  for (const auto* auth : matches) linphone_core_remove_auth_info(core, auth);
}

// The SDK looks a TURN credential up by the username alone, and takes the first
// of the entries that have a realm other than the TURN server's: ours, or an
// account's once its server has asked for it. So put the others of this username
// behind the one added last.
inline void MoveBehindTurnCredential(LinphoneCore* core, const std::string& username) {
  std::vector<const LinphoneAuthInfo*> others;
  for (const auto* node = linphone_core_get_auth_info_list(core); node; node = bctbx_list_next(node)) {
    const auto* auth = static_cast<const LinphoneAuthInfo*>(bctbx_list_get_data(node));
    const char* name = linphone_auth_info_get_username(auth);
    const char* realm = linphone_auth_info_get_realm(auth);
    if (name && username == name && !(realm && std::strcmp(realm, kTurnRealm) == 0)) {
      others.push_back(auth);
    }
  }
  for (const auto* auth : others) {
    auto* copy = linphone_auth_info_clone(auth);
    linphone_core_remove_auth_info(core, auth);
    linphone_core_add_auth_info(core, copy);
    linphone_auth_info_unref(copy);
  }
}

// Replaces the whole policy and any TURN credential. A null server disables
// STUN. The SDK has one server for STUN and TURN, so give at most one of them.
inline bool SetNatPolicy(LinphoneCore* core, const char* stun_server, bool ice,
                         const TurnServer* turn = nullptr) {
  auto* policy = linphone_core_create_nat_policy(core);
  if (!policy) return false;
  linphone_nat_policy_enable_stun(policy, stun_server ? TRUE : FALSE);
  if (stun_server) linphone_nat_policy_set_stun_server(policy, stun_server);
  linphone_nat_policy_enable_ice(policy, ice ? TRUE : FALSE);
  linphone_nat_policy_enable_turn(policy, turn ? TRUE : FALSE);
  linphone_nat_policy_enable_upnp(policy, FALSE);
  RemoveTurnCredentials(core);
  if (turn) {
    const std::string server = turn->host + ":" + std::to_string(turn->port);
    linphone_nat_policy_set_stun_server(policy, server.c_str());
    linphone_nat_policy_set_stun_server_username(policy, turn->username.c_str());
    linphone_nat_policy_enable_udp_turn_transport(policy, turn->transport == "udp");
    linphone_nat_policy_enable_tcp_turn_transport(policy, turn->transport == "tcp");
    linphone_nat_policy_enable_tls_turn_transport(policy, turn->transport == "tls");
    auto* auth = linphone_factory_create_auth_info(linphone_factory_get(), turn->username.c_str(),
                                                   nullptr, turn->password.c_str(), nullptr,
                                                   kTurnRealm, nullptr);
    if (auth) {
      linphone_core_add_auth_info(core, auth);
      linphone_auth_info_unref(auth);
      MoveBehindTurnCredential(core, turn->username);
    }
  }
  linphone_core_set_nat_policy(core, policy);
  linphone_nat_policy_unref(policy);
  return true;
}

// The SDK applies a new gain to a muted stream too, which would open its
// microphone. Setting the Core's microphone state again restores every mute.
inline void SetMicrophoneGain(LinphoneCore* core, LinphoneConference* conference, float decibels) {
  const bool changed = linphone_core_get_mic_gain_db(core) != decibels;
  linphone_core_set_mic_gain_db(core, decibels);
  SetCoreMicrophoneEnabled(core, conference, linphone_core_mic_enabled(core));
  // The mixer's microphone stream reads the gain only when it is created, so
  // join again. While another call locks the audio the SDK would not let the
  // local user back in; the gain then applies at the next join.
  if (changed && conference && linphone_conference_is_in(conference) &&
      !linphone_core_sound_resources_locked(core)) {
    LeaveLocalMixer(conference);
    JoinLocalMixer(conference);
  }
}

// Only calls that start afterwards use these. False, and nothing changed, when
// the SDK was built without the encryption.
inline bool SetMediaEncryption(LinphoneCore* core, LinphoneMediaEncryption encryption,
                               bool mandatory) {
  if (encryption != LinphoneMediaEncryptionNone &&
      !linphone_core_media_encryption_supported(core, encryption)) {
    return false;
  }
  if (linphone_core_set_media_encryption(core, encryption) != 0) return false;
  linphone_core_set_media_encryption_mandatory(core, mandatory ? TRUE : FALSE);
  return true;
}

inline void SetDtmfInfo(LinphoneCore* core, bool sip_info) {
  linphone_core_set_use_info_for_dtmf(core, sip_info ? TRUE : FALSE);
  linphone_core_set_use_rfc2833_for_dtmf(core, sip_info ? FALSE : TRUE);
}

// New connections use these. `root_ca` may be empty, which leaves the choice to
// the SDK.
inline void SetTlsPolicy(LinphoneCore* core, const std::string& root_ca, bool verify) {
  linphone_core_set_root_ca(core, root_ca.empty() ? nullptr : root_ca.c_str());
  linphone_core_verify_server_certificates(core, verify ? TRUE : FALSE);
  linphone_core_verify_server_cn(core, verify ? TRUE : FALSE);
}

// New calls use these; no value leaves a setting as it is. False, and nothing
// changed, when a filter that has to be turned on is missing. The automatic
// gain is part of the SDK's volume filter, which every stream has.
inline bool SetAudioProcessing(LinphoneCore* core, std::optional<bool> echo_cancellation,
                               std::optional<bool> noise_suppression,
                               std::optional<bool> automatic_gain) {
  if (noise_suppression.value_or(false) &&
      !linphone_core_is_media_filter_supported(core, "MSNoiseSuppressor")) {
    return false;
  }
  if (echo_cancellation) {
    linphone_core_enable_echo_cancellation(core, *echo_cancellation ? TRUE : FALSE);
  }
  if (noise_suppression) {
    linphone_core_enable_noise_suppression(core, *noise_suppression ? TRUE : FALSE);
  }
  if (automatic_gain) linphone_core_enable_agc(core, *automatic_gain ? TRUE : FALSE);
  return true;
}

// The SDK applies a new playback gain to its current call, which would unmute
// that call's speaker, and the mixer's local stream reads it only when it is
// created, as with the microphone gain below.
inline void SetSpeakerGain(LinphoneCore* core, LinphoneConference* conference, float decibels) {
  const bool changed = linphone_core_get_playback_gain_db(core) != decibels;
  std::vector<LinphoneCall*> silent;
  for (const auto* entry = linphone_core_get_calls(core); entry; entry = entry->next) {
    auto* call = static_cast<LinphoneCall*>(entry->data);
    if (linphone_call_get_speaker_muted(call)) silent.push_back(call);
  }
  linphone_core_set_playback_gain_db(core, decibels);
  for (auto* call : silent) linphone_call_set_speaker_muted(call, TRUE);
  if (changed && conference && linphone_conference_is_in(conference) &&
      !linphone_core_sound_resources_locked(core)) {
    LeaveLocalMixer(conference);
    JoinLocalMixer(conference);
  }
}

// Goes into a SIP header, so it must not contain spaces or control characters.
inline bool IsUserAgentToken(std::string_view text) {
  return !text.empty() && std::none_of(text.begin(), text.end(), [](unsigned char byte) {
    return byte <= 0x20 || byte == 0x7f;
  });
}

inline bool HasWavExtension(std::string_view path) {
  if (path.size() <= 4) return false;
  std::string extension(path.substr(path.size() - 4));
  for (char& c : extension) {
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
  }
  return extension == ".wav";
}

// The SDK's WAV writer takes the first ".wav" anywhere in a path for its
// extension, so it cannot write into a directory with that in its path.
inline bool CanHoldRecordings(std::string_view directory) {
  return directory.find(".wav") == std::string_view::npos;
}

// The SDK's file player reads every WAV file as 16-bit PCM, so anything else
// would be loud noise. It accepts only a leading `fmt ` chunk and looks at no
// more than 30 chunks. Returns the sample rate.
inline std::optional<int> ReadWavSampleRate(std::istream& file) {
  unsigned char bytes[36];
  const auto read = [&](std::streamsize size) {
    return static_cast<bool>(file.read(reinterpret_cast<char*>(bytes), size));
  };
  const auto number = [&](int offset, int size) {
    uint32_t value = 0;
    for (int i = size; i-- > 0;) value = value << 8 | bytes[offset + i];
    return value;
  };
  if (!read(36) || std::memcmp(bytes, "RIFF", 4) != 0 || std::memcmp(bytes + 8, "WAVEfmt ", 8) != 0) {
    return std::nullopt;
  }
  const uint32_t format_size = number(16, 4), channels = number(22, 2), rate = number(24, 4);
  if (format_size < 16 || number(20, 2) != 1 || channels < 1 || channels > 2 || rate < 1000 ||
      rate > 192000 || number(32, 2) != 2 * channels || number(34, 2) != 16) {
    return std::nullopt;
  }
  file.seekg(format_size - 16, std::ios::cur);
  for (int chunk = 0; chunk < 30 && read(8); ++chunk) {
    const uint32_t size = number(4, 4);
    if (std::memcmp(bytes, "data", 4) == 0) {
      return size > 0 && file.peek() != std::istream::traits_type::eof()
                 ? std::optional<int>(static_cast<int>(rate))
                 : std::nullopt;
    }
    file.seekg(size, std::ios::cur);
  }
  return std::nullopt;
}

// Keeps the app's ringtone and do-not-disturb apart, so that either can change
// first. The path is in the encoding that the SDK opens files with.
class Ringtone {
 public:
  // Call once after the Core started: that is when the SDK picks its own.
  void Attach(LinphoneCore* core) {
    const char* ring = linphone_core_get_ring(core);
    original_ = ring ? ring : "";
  }

  void Select(std::string path) { custom_ = std::move(path); }

  void Apply(LinphoneCore* core, bool silent) const {
    // A system ringtone would replace the file. This selects the SDK's ringtone
    // when there is none, so the ring has to follow.
    linphone_core_enable_native_ringing(core, FALSE);
    const auto& ring = custom_.empty() ? original_ : custom_;
    linphone_core_set_ring(core, silent || ring.empty() ? nullptr : ring.c_str());
  }

  void Clear() {
    original_.clear();
    custom_.clear();
  }

 private:
  std::string original_, custom_;
};

inline bool SetRingerDevice(LinphoneCore* core, const std::string& id) {
  auto* devices = linphone_core_get_extended_audio_devices(core);
  LinphoneAudioDevice* selected = nullptr;
  for (const auto* entry = devices; entry; entry = entry->next) {
    auto* device = static_cast<LinphoneAudioDevice*>(entry->data);
    const char* device_id = linphone_audio_device_get_id(device);
    if (device_id && id == device_id &&
        linphone_audio_device_has_capability(device, LinphoneAudioDeviceCapabilityPlay)) {
      selected = device;
    }
  }
  if (selected) {
    for (const auto* entry = devices; entry; entry = entry->next) {
      auto* device = static_cast<LinphoneAudioDevice*>(entry->data);
      linphone_audio_device_set_use_for_ringing(device, device == selected ? TRUE : FALSE);
    }
  }
  bctbx_list_free_with_data(devices, [](void* device) {
    linphone_audio_device_unref(static_cast<LinphoneAudioDevice*>(device));
  });
  return selected != nullptr;
}

// The SDK moves a running ringtone together with its call's output. With
// `keep_ringer`, a ringing call gets the new output once it is answered.
inline void SetOutputDevice(LinphoneCore* core, LinphoneConference* conference,
                            LinphoneAudioDevice* device, bool keep_ringer) {
  linphone_core_set_default_output_audio_device(core, device);
  std::vector<LinphoneCall*> others;
  bool ringing = false;
  for (const auto* entry = linphone_core_get_calls(core); entry; entry = entry->next) {
    auto* call = static_cast<LinphoneCall*>(entry->data);
    if (linphone_call_get_state(call) == LinphoneCallStateIncomingReceived) ringing = true;
    else others.push_back(call);
  }
  if (!keep_ringer || !ringing) {
    linphone_core_set_output_audio_device(core, device);
    return;
  }
  for (auto* call : others) linphone_call_set_output_audio_device(call, device);
  if (conference) linphone_conference_set_output_audio_device(conference, device);
}

// Call after answering: SetOutputDevice may have skipped this call.
inline void UseDefaultOutputDevice(LinphoneCore* core, LinphoneCall* call) {
  const auto* wanted = linphone_core_get_default_output_audio_device(core);
  const auto* used = linphone_call_get_output_audio_device(call);
  if (wanted && used && wanted != used) {
    linphone_call_set_output_audio_device(call, const_cast<LinphoneAudioDevice*>(wanted));
  }
}

// Plays one WAV file, or a part of it, on the selected output device. Poll it
// after each Core iteration: that also releases the player outside its callback.
class FilePlayback {
 public:
  enum class Result { kStarted, kInvalidRange, kFailed };

  FilePlayback() = default;
  ~FilePlayback() { Stop(); }
  FilePlayback(const FilePlayback&) = delete;
  FilePlayback& operator=(const FilePlayback&) = delete;

  // Keeps a running playback unless the new one can start.
  Result Start(LinphoneCore* core, const char* path, int sample_rate, int64_t start_ms,
               std::optional<int64_t> end_ms) {
    const auto* device = linphone_core_get_default_output_audio_device(core);
    if (!device) return Result::kFailed;
    Player player(linphone_core_create_local_player(core, linphone_audio_device_get_id(device),
                                                    nullptr, nullptr),
                  linphone_player_unref);
    if (!player || linphone_player_open(player.get(), path) != 0) return Result::kFailed;
    const int duration = linphone_player_get_duration(player.get());
    if (start_ms >= duration) return Result::kInvalidRange;
    // The SDK seeks to a byte, which can be in the middle of a sample.
    while (start_ms * sample_rate % 1000 != 0) --start_ms;
    if (start_ms > 0) linphone_player_seek(player.get(), static_cast<int>(start_ms));
    Stop();
    if (linphone_player_start(player.get()) != 0) return Result::kFailed;
    player_ = std::move(player);
    end_ms_ = end_ms && *end_ms < duration ? end_ms : std::nullopt;
    return Result::kStarted;
  }

  // At the end of the file the SDK pauses the player and rewinds it.
  void Poll() {
    if (player_ && (linphone_player_get_state(player_.get()) != LinphonePlayerPlaying ||
                    (end_ms_ && linphone_player_get_current_position(player_.get()) >= *end_ms_))) {
      Stop();
    }
  }

  void Stop() {
    if (!player_) return;
    linphone_player_close(player_.get());
    player_.reset();
  }

  bool active() const { return player_ != nullptr; }

 private:
  using Player = std::unique_ptr<LinphonePlayer, void (*)(LinphonePlayer*)>;
  Player player_{nullptr, linphone_player_unref};
  std::optional<int64_t> end_ms_;
};

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_MANAGED_SETTINGS_H_
