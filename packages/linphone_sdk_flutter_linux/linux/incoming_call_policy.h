#ifndef LINPHONE_SDK_FLUTTER_INCOMING_CALL_POLICY_H_
#define LINPHONE_SDK_FLUTTER_INCOMING_CALL_POLICY_H_

#include <linphone/enums/call-enums.h>

namespace linphone_sdk_flutter {

// A live INVITE can be answered or declined before or after early media.
// A push-only placeholder is not part of the foreground call facade.
constexpr bool IsRingingIncomingCall(LinphoneCallState state) {
  return state == LinphoneCallStateIncomingReceived ||
         state == LinphoneCallStateIncomingEarlyMedia;
}

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_INCOMING_CALL_POLICY_H_
