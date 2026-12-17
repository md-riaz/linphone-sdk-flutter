#include "../sip_contract.h"

#include <cstdlib>
#include <cstring>
#include <iostream>

using linphone_sdk_flutter_linux::CallName;
using linphone_sdk_flutter_linux::IsSipUri;
using linphone_sdk_flutter_linux::RegistrationName;

void Check(bool condition, const char* name) {
  if (!condition) {
    std::cerr << "Failed: " << name << '\n';
    std::exit(1);
  }
}

bool Same(const char* actual, const char* expected) {
  return actual != nullptr && std::strcmp(actual, expected) == 0;
}

int main() {
  Check(Same(RegistrationName(LinphoneRegistrationOk), "Ok"), "Registration Ok");
  Check(Same(RegistrationName(LinphoneRegistrationCleared), "Cleared"),
        "Registration Cleared");
  Check(Same(RegistrationName(LinphoneRegistrationFailed), "Failed"),
        "Registration Failed");
  Check(Same(CallName(LinphoneCallStateIncomingReceived), "IncomingReceived"),
        "IncomingReceived");
  Check(Same(CallName(LinphoneCallStateStreamsRunning), "StreamsRunning"),
        "StreamsRunning");
  Check(Same(CallName(LinphoneCallStateEnd), "End"), "End");
  Check(Same(CallName(LinphoneCallStateReleased), "Released"), "Released");
  Check(IsSipUri("sip:100@example.test"), "SIP identity");
  Check(IsSipUri("SIPS:example.test:5061"), "SIPS registrar");
  Check(!IsSipUri(nullptr), "null URI rejected");
  Check(!IsSipUri("sip:"), "missing target rejected");
  Check(!IsSipUri("mailto:100@example.test"), "non-SIP scheme rejected");
  Check(!IsSipUri("sip:foo\r\n@example.test"), "newline rejected");
  Check(!IsSipUri("sip: foo@example.test"), "whitespace rejected");
}
