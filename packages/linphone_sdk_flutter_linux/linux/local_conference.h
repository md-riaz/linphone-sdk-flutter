#ifndef LINPHONE_SDK_FLUTTER_LOCAL_CONFERENCE_H_
#define LINPHONE_SDK_FLUTTER_LOCAL_CONFERENCE_H_

#include <linphone/core.h>

#include <algorithm>
#include <vector>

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

// Membership and the joined flag change without a conference state change, so
// adapters compare whole snapshots to decide when to report one.
struct LocalConferenceSnapshot {
  LinphoneConferenceState state = LinphoneConferenceStateNone;
  bool joined = false;
  std::vector<LinphoneCall*> calls;

  bool operator==(const LocalConferenceSnapshot& other) const {
    return state == other.state && joined == other.joined && calls == other.calls;
  }
};

inline LocalConferenceSnapshot ReadLocalConference(LinphoneCore* core,
                                                   const LinphoneConference* conference) {
  return {linphone_conference_get_state(conference), linphone_conference_is_in(conference) != 0,
          ConferenceCalls(core, conference)};
}

inline bool ConferenceHasRemote(LinphoneCore* core, const LinphoneConference* conference,
                                const LinphoneCall* call) {
  const auto members = ConferenceCalls(core, conference);
  return std::any_of(members.begin(), members.end(),
                     [&](const auto* member) { return HasSameRemote(member, call); });
}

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
  if (!linphone_conference_is_in(conference)) linphone_conference_enter(conference);
  return linphone_conference_is_in(conference);
}

// Joins every leg and the local user, or takes the admitted legs out again.
// Hold a reference to each leg and to the conference during this call.
inline bool MergeCalls(LinphoneConference* conference, const std::vector<LinphoneCall*>& legs) {
  std::vector<LinphoneCall*> joined;
  for (auto* leg : legs) {
    if (linphone_conference_add_participant(conference, leg) != 0) break;
    joined.push_back(leg);
  }
  if (joined.size() == legs.size() && JoinLocalMixer(conference)) return true;
  for (auto* leg : joined) RemoveConferenceCall(conference, leg);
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
