#ifndef LINPHONE_SDK_FLUTTER_LOCAL_CONFERENCE_H_
#define LINPHONE_SDK_FLUTTER_LOCAL_CONFERENCE_H_

#include <linphone/core.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "sip_rules.h"

// Local mixer rules shared by the Linux and Windows adapters. Keep both copies
// identical. They compensate for Liblinphone 5.5.49 behavior that its public
// headers do not document. Call only on the thread that iterates the Core.
namespace linphone_sdk_flutter {

inline bool IsEndedCallState(LinphoneCallState state) {
  return state == LinphoneCallStateEnd || state == LinphoneCallStateError ||
         state == LinphoneCallStateReleased;
}

// The SDK hangs up an existing leg when another call to the same peer joins.
inline bool HasSameRemote(const LinphoneCall* left, const LinphoneCall* right) {
  const auto* a = linphone_call_get_remote_address(left);
  const auto* b = linphone_call_get_remote_address(right);
  return a && b && linphone_address_weak_equal(a, b);
}

inline bool IsCallRecording(const LinphoneCall* call) {
  const auto* params = linphone_call_get_params(call);
  return params && linphone_call_params_is_recording(params);
}

// Joining the mixer makes the SDK hold the current standalone call.
inline bool JoiningInterruptsRecording(LinphoneCore* core) {
  const auto* current = linphone_core_get_current_call(core);
  return current && IsCallRecording(current);
}

inline std::vector<LinphoneCall*> ConferenceCalls(LinphoneCore* core,
                                                  const LinphoneConference* conference) {
  std::vector<LinphoneCall*> calls;
  for (const auto* entry = linphone_core_get_calls(core); entry; entry = entry->next) {
    auto* call = static_cast<LinphoneCall*>(entry->data);
    if (!IsEndedCallState(linphone_call_get_state(call)) &&
        linphone_call_get_conference(call) == conference) {
      calls.push_back(call);
    }
  }
  return calls;
}

// Membership, the joined flag and the local microphone change without a
// conference state change, so adapters compare whole snapshots to decide when to
// report one. Without a mixer the microphone counts as not muted.
struct LocalConferenceSnapshot {
  LinphoneConferenceState state = LinphoneConferenceStateNone;
  bool joined = false;
  bool microphone_muted = false;
  std::vector<LinphoneCall*> calls;
  // Filled by ConferenceSpeakers.
  std::vector<LinphoneCall*> speaking;
  bool local_speaking = false;

  bool operator==(const LocalConferenceSnapshot& other) const {
    return state == other.state && joined == other.joined &&
           microphone_muted == other.microphone_muted && calls == other.calls &&
           speaking == other.speaking && local_speaking == other.local_speaking;
  }
};

inline LocalConferenceSnapshot ReadLocalConference(LinphoneCore* core,
                                                   const LinphoneConference* conference) {
  const auto state = linphone_conference_get_state(conference);
  return {state, linphone_conference_is_in(conference) != 0,
          state == LinphoneConferenceStateCreated &&
              linphone_conference_get_microphone_muted(conference) != 0,
          ConferenceCalls(core, conference),
          {},
          false};
}

// Who speaks in the local mixer. The SDK's own speaking callback needs volumes
// from a remote mixer, so this reads the levels: a leg's received audio before
// it enters the mixer, and the microphone of the mixer's local stream. Samples
// at most every 200 ms and answers with the last result in between.
class ConferenceSpeakers {
 public:
  void Apply(LinphoneCore* core, const LinphoneConference* conference,
             LocalConferenceSnapshot& snapshot) {
    const auto now = std::chrono::duration_cast<std::chrono::milliseconds>(
                         std::chrono::steady_clock::now().time_since_epoch())
                         .count();
    if (now >= next_sample_ms_) {
      next_sample_ms_ = now + 200;
      speaking_.clear();
      for (auto* call : snapshot.calls) {
        if (linphone_call_get_state(call) != LinphoneCallStateStreamsRunning) {
          // A held leg gets no audio, so its level would stay as it was.
          legs_.Forget(call);
        } else if (legs_.Update(call, linphone_call_get_play_volume(call), now)) {
          speaking_.push_back(call);
        }
      }
      local_speaking_ = false;
      if (snapshot.joined && snapshot.state == LinphoneConferenceStateCreated &&
          !snapshot.microphone_muted && linphone_core_mic_enabled(core)) {
        local_speaking_ = local_.Update(0, linphone_conference_get_input_volume(conference), now);
      } else {
        local_.Clear();
      }
    }
    for (auto* call : snapshot.calls) {
      if (std::find(speaking_.begin(), speaking_.end(), call) != speaking_.end()) {
        snapshot.speaking.push_back(call);
      }
    }
    // Leaving and muting count at once.
    snapshot.local_speaking = local_speaking_ && snapshot.joined && !snapshot.microphone_muted &&
                              linphone_core_mic_enabled(core);
  }

  void Clear() {
    legs_.Clear();
    local_.Clear();
    speaking_.clear();
    local_speaking_ = false;
    next_sample_ms_ = 0;
  }

 private:
  SpeakerDetector<const LinphoneCall*> legs_;
  SpeakerDetector<int> local_;
  std::vector<const LinphoneCall*> speaking_;
  bool local_speaking_ = false;
  int64_t next_sample_ms_ = 0;
};

// The SDK copies the conference's mute setting to every member call. There it
// silences the mixed audio for that peer, and it stays when the call leaves. So
// keep one of these around each SDK call that applies the setting.
class LegMicrophoneScope {
 public:
  LegMicrophoneScope(LinphoneCore* core, const LinphoneConference* conference) {
    for (auto* call : ConferenceCalls(core, conference)) {
      legs_.emplace_back(call, linphone_call_get_microphone_muted(call));
    }
  }
  ~LegMicrophoneScope() {
    for (const auto& [call, muted] : legs_) linphone_call_set_microphone_muted(call, muted);
  }
  LegMicrophoneScope(const LegMicrophoneScope&) = delete;
  LegMicrophoneScope& operator=(const LegMicrophoneScope&) = delete;

 private:
  std::vector<std::pair<LinphoneCall*, bool_t>> legs_;
};

// The Core microphone switch applies the conference's mute setting again, so
// use this instead of linphone_core_enable_mic(). `conference` may be null.
// It keeps the own mute of a standalone call: the SDK writes back what it reads
// from the call's audio stream, which every call has from its start.
inline void SetCoreMicrophoneEnabled(LinphoneCore* core, const LinphoneConference* conference,
                                     bool enabled) {
  std::optional<LegMicrophoneScope> legs;
  if (conference) legs.emplace(core, conference);
  linphone_core_enable_mic(core, enabled ? TRUE : FALSE);
}

// Mutes only the local user. The mixer keeps the setting while they are away,
// and a new conference starts with a new mixer.
inline bool SetMixerMicrophoneMuted(LinphoneConference* conference, bool muted) {
  const LegMicrophoneScope legs(linphone_conference_get_core(conference), conference);
  linphone_conference_set_microphone_muted(conference, muted ? TRUE : FALSE);
  return (linphone_conference_get_microphone_muted(conference) != 0) == muted;
}

inline bool ConferenceHasRemote(LinphoneCore* core, const LinphoneConference* conference,
                                const LinphoneCall* call) {
  const auto members = ConferenceCalls(core, conference);
  return std::any_of(members.begin(), members.end(),
                     [&](const auto* member) { return HasSameRemote(member, call); });
}

// Audio statistics of one leg. The SDK reports 0 for values that it has not
// measured, so those are empty here and a real zero stays a zero.
struct LegStatistics {
  std::string codec;
  std::optional<int64_t> clock_rate_hz, packets_sent, packets_received, packets_lost, packets_late;
  std::optional<double> loss_percent, late_percent, remote_loss_percent, round_trip_ms,
      jitter_buffer_ms, receive_kbps, send_kbps;
  std::optional<double> received_level_db, sent_level_db, quality;
  const char* media_encryption = nullptr;  // Null without running media.
};

inline const char* MediaEncryptionName(LinphoneMediaEncryption encryption) {
  switch (encryption) {
    case LinphoneMediaEncryptionNone: return "none";
    case LinphoneMediaEncryptionSRTP: return "srtp";
    case LinphoneMediaEncryptionZRTP: return "zrtp";
    case LinphoneMediaEncryptionDTLS: return "dtlsSrtp";
  }
  return nullptr;
}

inline LegStatistics ReadLegStatistics(LinphoneCall* call) {
  LegStatistics leg;
  const auto measured = [](double value) {
    return std::isfinite(value) ? std::optional<double>(value) : std::nullopt;
  };
  const auto positive = [](double value) {
    return std::isfinite(value) && value > 0 ? std::optional<double>(value) : std::nullopt;
  };
  const auto* params = linphone_call_get_current_params(call);
  if (const auto* codec =
          params ? linphone_call_params_get_used_audio_payload_type(params) : nullptr) {
    if (const char* name = linphone_payload_type_get_mime_type(codec)) leg.codec = name;
    const int rate = linphone_payload_type_get_clock_rate(codec);
    if (rate > 0) leg.clock_rate_hz = rate;
    leg.media_encryption = MediaEncryptionName(linphone_call_params_get_media_encryption(params));
  }
  const auto level = [](float db) {
    return std::isfinite(db) && db > LINPHONE_VOLUME_DB_LOWEST ? std::optional<double>(db)
                                                              : std::nullopt;
  };
  // A level stays as it was while no audio passes its meter.
  const auto state = linphone_call_get_state(call);
  if (state == LinphoneCallStateStreamsRunning || state == LinphoneCallStatePausedByRemote) {
    leg.received_level_db = level(linphone_call_get_play_volume(call));
  }
  // In the local mixer the SDK unlinks a leg's own send meter.
  if (state == LinphoneCallStateStreamsRunning && !linphone_call_get_conference(call)) {
    leg.sent_level_db = level(linphone_call_get_record_volume(call));
  }
  if (!IsEndedCallState(state)) {
    const float quality = linphone_call_get_current_quality(call);
    if (quality >= 0) leg.quality = quality;
  }
  auto* stats = linphone_call_get_audio_stats(call);
  if (!stats) return leg;
  leg.packets_sent = static_cast<int64_t>(linphone_call_stats_get_rtp_packet_sent(stats));
  leg.packets_received = static_cast<int64_t>(linphone_call_stats_get_rtp_packet_recv(stats));
  if (*leg.packets_received > 0) {
    leg.packets_lost = linphone_call_stats_get_rtp_cum_packet_loss(stats);
    leg.packets_late =
        static_cast<int64_t>(linphone_call_stats_get_late_packets_cumulative_number(stats));
    leg.loss_percent = measured(linphone_call_stats_get_local_loss_rate(stats));
    leg.late_percent = measured(linphone_call_stats_get_local_late_rate(stats));
    leg.receive_kbps = measured(linphone_call_stats_get_download_bandwidth(stats));
  }
  if (*leg.packets_sent > 0) {
    leg.send_kbps = measured(linphone_call_stats_get_upload_bandwidth(stats));
  }
  leg.jitter_buffer_ms = positive(linphone_call_stats_get_jitter_buffer_size_ms(stats));
  leg.round_trip_ms = positive(linphone_call_stats_get_round_trip_delay(stats) * 1000.0);
  // A round trip needs a report from the peer, and so does the loss it saw.
  if (leg.round_trip_ms) {
    leg.remote_loss_percent = measured(linphone_call_stats_get_receiver_loss_rate(stats));
  }
  linphone_call_stats_unref(stats);
  return leg;
}

// The kind of device only: device names can identify people.
inline const char* AudioRouteName(const LinphoneAudioDevice* device) {
  if (!device) return nullptr;
  switch (linphone_audio_device_get_type(device)) {
    case LinphoneAudioDeviceTypeMicrophone:
      return "Microphone";
    case LinphoneAudioDeviceTypeEarpiece:
      return "Earpiece";
    case LinphoneAudioDeviceTypeSpeaker:
      return "Speaker";
    case LinphoneAudioDeviceTypeBluetooth:
      return "Bluetooth";
    case LinphoneAudioDeviceTypeBluetoothA2DP:
      return "BluetoothA2DP";
    case LinphoneAudioDeviceTypeTelephony:
      return "Telephony";
    case LinphoneAudioDeviceTypeAuxLine:
      return "AuxLine";
    case LinphoneAudioDeviceTypeGenericUsb:
      return "GenericUsb";
    case LinphoneAudioDeviceTypeHeadset:
      return "Headset";
    case LinphoneAudioDeviceTypeHeadphones:
      return "Headphones";
    case LinphoneAudioDeviceTypeHearingAid:
      return "HearingAid";
    case LinphoneAudioDeviceTypeHdmi:
      return "Hdmi";
    default:
      return "Unknown";
  }
}

// The SDK default is the WebRTC canceller when its media plugin is loaded. It
// needs at least 16 kHz, so the SDK runs 8 kHz calls (PCMU, PCMA) without any
// echo cancellation. Speex covers every rate. The local mixer runs at 16 kHz.
//
// A stream picks its canceller when it is created, and the SDK creates a call's
// stream long before the call is answered or resumed. So Speex stays selected,
// and WebRTC is selected only while the SDK creates the mixer's local stream.
constexpr char kStandaloneEchoCanceller[] = "MSSpeexEC";
constexpr char kMixerEchoCanceller[] = "MSWebRTCAEC";

inline void UseStandaloneEchoCanceller(LinphoneCore* core) {
  linphone_core_set_echo_canceller_filter_name(core, kStandaloneEchoCanceller);
}

// The canceller of the local user's stream in the mixer.
inline const char* MixerEchoCanceller(LinphoneCore* core) {
  return linphone_core_is_media_filter_supported(core, kMixerEchoCanceller)
             ? kMixerEchoCanceller
             : kStandaloneEchoCanceller;
}

// Keep it alive around each SDK call that can join the local user.
class MixerEchoCancellerScope {
 public:
  explicit MixerEchoCancellerScope(LinphoneCore* core) : core_(core) {
    linphone_core_set_echo_canceller_filter_name(core_, MixerEchoCanceller(core_));
  }
  ~MixerEchoCancellerScope() { UseStandaloneEchoCanceller(core_); }
  MixerEchoCancellerScope(const MixerEchoCancellerScope&) = delete;
  MixerEchoCancellerScope& operator=(const MixerEchoCancellerScope&) = delete;

 private:
  LinphoneCore* core_;
};

inline LinphoneConference* CreateLocalConference(LinphoneCore* core) {
  // SDK 5.5.49 crashes when it creates a conference without an account.
  if (!linphone_core_get_default_account(core)) return nullptr;
  auto* params = linphone_core_create_conference_params_2(core, nullptr);
  if (!params) return nullptr;
  linphone_conference_params_enable_audio(params, TRUE);
  linphone_conference_params_enable_video(params, FALSE);
  linphone_conference_params_enable_chat(params, FALSE);
  linphone_conference_params_enable_local_participant(params, TRUE);
  // Keep the mixer when one leg remains instead of ending the conference.
  linphone_conference_params_enable_one_participant_conference(params, TRUE);
  auto* conference = linphone_core_create_conference_with_params(core, params);
  linphone_conference_params_unref(params);
  return conference;
}

// Only the deprecated overload selects a participant by call session instead of
// peer address. Its 5.5.49 result is not a status (0 and 1 both follow
// successful removals), so check the membership instead.
inline bool RemoveConferenceCall(LinphoneConference* conference, LinphoneCall* call) {
#if defined(_MSC_VER)
#pragma warning(push)
#pragma warning(disable : 4996)
#else
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
#endif
  linphone_conference_remove_participant_3(conference, call);
#if defined(_MSC_VER)
#pragma warning(pop)
#else
#pragma GCC diagnostic pop
#endif
  return linphone_call_get_conference(call) != conference;
}

// linphone_conference_leave() always returns 0.
inline bool LeaveLocalMixer(LinphoneConference* conference) {
  if (linphone_conference_is_in(conference)) linphone_conference_leave(conference);
  return !linphone_conference_is_in(conference);
}

// Fails while a standalone call is still being set up.
inline bool JoinLocalMixer(LinphoneConference* conference) {
  if (!linphone_conference_is_in(conference)) {
    const MixerEchoCancellerScope echo(linphone_conference_get_core(conference));
    linphone_conference_enter(conference);
  }
  return linphone_conference_is_in(conference);
}

// Also joins the local user when the call is running, but not when it is held.
inline bool AddConferenceCall(LinphoneConference* conference, LinphoneCall* call) {
  const MixerEchoCancellerScope echo(linphone_conference_get_core(conference));
  return linphone_conference_add_participant(conference, call) == 0;
}

// Joins every leg and the local user, or takes the admitted legs out again.
// Hold a reference to each leg and to the conference during this call.
inline bool MergeCalls(LinphoneConference* conference, const std::vector<LinphoneCall*>& legs) {
  std::vector<LinphoneCall*> joined, muted, silent;
  for (auto* leg : legs) {
    if (linphone_call_get_microphone_muted(leg)) muted.push_back(leg);
    if (linphone_call_get_speaker_muted(leg)) silent.push_back(leg);
  }
  // A leg's speaker mute works before the mixer, so the others would not hear
  // that peer either.
  for (auto* leg : silent) linphone_call_set_speaker_muted(leg, FALSE);
  for (auto* leg : legs) {
    if (!AddConferenceCall(conference, leg)) break;
    joined.push_back(leg);
  }
  if (joined.size() == legs.size() && JoinLocalMixer(conference)) {
    // The conference's microphone rules from here on. A leg's own mute would
    // silence the whole mix for that peer.
    for (auto* leg : muted) linphone_call_set_microphone_muted(leg, FALSE);
    return true;
  }
  for (auto* leg : joined) RemoveConferenceCall(conference, leg);
  // A failed merge must not open a muted call's microphone.
  for (auto* leg : muted) linphone_call_set_microphone_muted(leg, TRUE);
  for (auto* leg : silent) linphone_call_set_speaker_muted(leg, TRUE);
  // Terminating a mixer that still has legs would hang them up.
  const auto state = linphone_conference_get_state(conference);
  if (linphone_conference_get_participant_count(conference) == 0 &&
      (state == LinphoneConferenceStateCreationPending ||
       state == LinphoneConferenceStateCreated)) {
    linphone_conference_terminate(conference);
  }
  return false;
}

// The SDK does not report a recorder that cannot open its file: starting always
// returns 0 and is_recording only means that a recorder exists. Check the file
// after stopping. The recorder closes with the mixer when a conference ends.
inline bool StartConferenceRecorder(LinphoneConference* conference, const char* path) {
  linphone_conference_start_recording(conference, path);
  return linphone_conference_is_recording(conference);
}

// Closes the file and writes the WAV header before it returns.
inline void StopConferenceRecorder(LinphoneConference* conference) {
  if (linphone_conference_is_recording(conference)) linphone_conference_stop_recording(conference);
}

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_LOCAL_CONFERENCE_H_
