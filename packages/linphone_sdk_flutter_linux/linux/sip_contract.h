#ifndef LINPHONE_SDK_FLUTTER_LINUX_SIP_CONTRACT_H_
#define LINPHONE_SDK_FLUTTER_LINUX_SIP_CONTRACT_H_

#include <linphone/linphonecore.h>

#include <algorithm>
#include <string_view>

namespace linphone_sdk_flutter_linux {

inline const char* RegistrationName(LinphoneRegistrationState state) {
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

inline const char* CallName(LinphoneCallState state) {
#define CALL_STATE(name) case LinphoneCallState##name: return #name;
  switch (state) {
    CALL_STATE(Idle)
    CALL_STATE(IncomingReceived)
    CALL_STATE(PushIncomingReceived)
    CALL_STATE(OutgoingInit)
    CALL_STATE(OutgoingProgress)
    CALL_STATE(OutgoingRinging)
    CALL_STATE(OutgoingEarlyMedia)
    CALL_STATE(Connected)
    CALL_STATE(StreamsRunning)
    CALL_STATE(Pausing)
    CALL_STATE(Paused)
    CALL_STATE(Resuming)
    CALL_STATE(Referred)
    CALL_STATE(Error)
    CALL_STATE(End)
    CALL_STATE(PausedByRemote)
    CALL_STATE(UpdatedByRemote)
    CALL_STATE(IncomingEarlyMedia)
    CALL_STATE(Updating)
    CALL_STATE(Released)
    CALL_STATE(EarlyUpdatedByRemote)
    CALL_STATE(EarlyUpdating)
  }
#undef CALL_STATE
  return nullptr;
}

inline bool StartsWithAsciiIgnoreCase(std::string_view value,
                                     std::string_view prefix) {
  if (value.size() <= prefix.size()) return false;
  for (size_t i = 0; i < prefix.size(); ++i) {
    char c = value[i];
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    if (c != prefix[i]) return false;
  }
  return true;
}

inline bool IsSipUri(const char* uri) {
  if (uri == nullptr) return false;
  const std::string_view value(uri);
  if (std::any_of(value.begin(), value.end(), [](unsigned char byte) {
        return byte <= 0x20 || byte == 0x7f;
      })) {
    return false;
  }
  return StartsWithAsciiIgnoreCase(value, "sip:") ||
         StartsWithAsciiIgnoreCase(value, "sips:");
}

}  // namespace linphone_sdk_flutter_linux

#endif  // LINPHONE_SDK_FLUTTER_LINUX_SIP_CONTRACT_H_
