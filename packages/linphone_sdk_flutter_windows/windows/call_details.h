#ifndef LINPHONE_SDK_FLUTTER_CALL_DETAILS_H_
#define LINPHONE_SDK_FLUTTER_CALL_DETAILS_H_

#include <linphone/core.h>

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>

#include "local_conference.h"
#include "sip_rules.h"

// Call and registration details shared by the Linux and Windows adapters. Keep
// both copies identical. An empty value means that the SDK does not know it.
namespace linphone_sdk_flutter {

inline const char* ReasonName(LinphoneReason reason) {
#define SDK_REASON(name) case LinphoneReason##name: return #name;
  switch (reason) {
    SDK_REASON(None)
    SDK_REASON(NoResponse)
    SDK_REASON(Forbidden)
    SDK_REASON(Declined)
    SDK_REASON(NotFound)
    SDK_REASON(NotAnswered)
    SDK_REASON(Busy)
    SDK_REASON(UnsupportedContent)
    SDK_REASON(BadEvent)
    SDK_REASON(IOError)
    SDK_REASON(DoNotDisturb)
    SDK_REASON(Unauthorized)
    SDK_REASON(NotAcceptable)
    SDK_REASON(NoMatch)
    SDK_REASON(MovedPermanently)
    SDK_REASON(Gone)
    SDK_REASON(TemporarilyUnavailable)
    SDK_REASON(AddressIncomplete)
    SDK_REASON(NotImplemented)
    SDK_REASON(BadGateway)
    SDK_REASON(SessionIntervalTooSmall)
    SDK_REASON(ServerTimeout)
    SDK_REASON(Unknown)
    SDK_REASON(Transferred)
    SDK_REASON(ConditionalRequestFailed)
    SDK_REASON(SasCheckRequired)
  }
#undef SDK_REASON
  return "Unknown";
}

inline const char* OutcomeName(LinphoneCallStatus status) {
#define SDK_OUTCOME(name) case LinphoneCall##name: return #name;
  switch (status) {
    SDK_OUTCOME(Success)
    SDK_OUTCOME(Aborted)
    SDK_OUTCOME(Missed)
    SDK_OUTCOME(Declined)
    SDK_OUTCOME(EarlyAborted)
    SDK_OUTCOME(AcceptedElsewhere)
    SDK_OUTCOME(DeclinedElsewhere)
  }
#undef SDK_OUTCOME
  return nullptr;
}

// Never contains a warning. `message` is the server's own text, which can name
// identities: untrusted, for display only.
struct SipResult {
  int sip_code = 0;
  const char* reason = nullptr;
  int retry_after_seconds = 0;
  std::string message = {};  // The reason phrase of the last SIP answer.

  bool empty() const { return sip_code <= 0 && !reason && retry_after_seconds <= 0; }
};

inline SipResult ReadSipResult(const LinphoneErrorInfo* info) {
  SipResult result;
  if (!info) return result;
  result.sip_code = linphone_error_info_get_protocol_code(info);
  const auto reason = linphone_error_info_get_reason(info);
  if (reason != LinphoneReasonNone) result.reason = ReasonName(reason);
  result.retry_after_seconds = linphone_error_info_get_retry_after(info);
  const char* phrase = linphone_error_info_get_phrase(info);
  if (result.sip_code > 0 && phrase) result.message = CleanUtf8(phrase);
  return result;
}

// `remote` is the direction in the peer's own media description: SendOnly means
// that the peer does not listen. While we hold the call, an Inactive answer can
// be the reply to our hold or a hold of its own, so that stays unknown.
inline std::optional<bool> IsHeldByRemote(LinphoneCallState state,
                                          std::optional<LinphoneMediaDirection> remote) {
  bool local_hold = false;
  switch (state) {
    case LinphoneCallStatePausedByRemote:
      return true;
    case LinphoneCallStatePausing:
    case LinphoneCallStatePaused:
    case LinphoneCallStateResuming:
      local_hold = true;
      break;
    case LinphoneCallStateStreamsRunning:
    case LinphoneCallStateUpdating:
    case LinphoneCallStateUpdatedByRemote:
      break;
    default:
      return std::nullopt;  // No negotiated media.
  }
  if (!remote) return std::nullopt;
  if (*remote == LinphoneMediaDirectionSendOnly) return true;
  if (*remote != LinphoneMediaDirectionInactive) return false;
  return local_hold ? std::nullopt : std::optional<bool>(true);
}

// The ended calls that an adapter keeps until the app takes them.
constexpr size_t kMaxEndedCalls = 100;

// When the SDK created the call, in milliseconds since 1970, to the second.
inline int64_t CallStartedAtMs(LinphoneCall* call) {
  const auto* log = linphone_call_get_call_log(call);
  return log ? static_cast<int64_t>(linphone_call_log_get_start_date(log)) * 1000 : 0;
}

// Connected time, to the second, and zero for a call that never connected. The
// SDK stores it in the log before it reports End or Error. While the call is
// live, linphone_call_get_duration() counts from the start until it connects,
// and only a connected call has the status Success.
inline int64_t CallDurationMs(LinphoneCall* call) {
  const auto* log = linphone_call_get_call_log(call);
  if (!log) return 0;
  int seconds = 0;
  if (IsEndedCallState(linphone_call_get_state(call))) {
    seconds = linphone_call_log_get_duration(log);
  } else if (linphone_call_log_get_status(log) == LinphoneCallSuccess) {
    seconds = linphone_call_get_duration(call);
  }
  return seconds > 0 ? static_cast<int64_t>(seconds) * 1000 : 0;
}

struct CallDetails {
  std::optional<bool> remote_held;
  std::optional<LinphoneCallState> transfer_state;
  const char* outcome = nullptr;
  SipResult result;
  std::string input_device_id, output_device_id;
};

inline CallDetails ReadCallDetails(LinphoneCall* call) {
  CallDetails details;
  const auto state = linphone_call_get_state(call);
  const auto* params = linphone_call_get_remote_params(call);
  std::optional<LinphoneMediaDirection> remote;
  if (params && linphone_call_params_audio_enabled(params)) {
    remote = linphone_call_params_get_audio_direction(params);
  }
  details.remote_held = IsHeldByRemote(state, remote);
  const auto transfer = linphone_call_get_transfer_state(call);
  if (transfer != LinphoneCallStateIdle) details.transfer_state = transfer;
  details.result = ReadSipResult(linphone_call_get_error_info(call));
  if (IsEndedCallState(state)) {
    const auto* log = linphone_call_get_call_log(call);
    if (log) details.outcome = OutcomeName(linphone_call_log_get_status(log));
    return details;
  }
  const auto id = [](const LinphoneAudioDevice* device) {
    const char* value = device ? linphone_audio_device_get_id(device) : nullptr;
    return std::string(value ? value : "");
  };
  details.input_device_id = id(linphone_call_get_input_audio_device(call));
  details.output_device_id = id(linphone_call_get_output_audio_device(call));
  return details;
}

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_CALL_DETAILS_H_
