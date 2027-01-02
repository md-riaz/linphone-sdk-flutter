// The groups of verify_plugin.cc for headers, routing, encryption, logs, audio
// levels, TURN and TLS. Included there, after the helpers that they use. Every
// group starts from a shutdown, so that each can also run on its own.

// A UDP socket that keeps what arrives and answers each REGISTER with 200.
struct Sink {
  int fd = -1;
  std::vector<std::string> received;

  void Open(uint32_t address_offset, uint16_t port) {
    fd = socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK + address_offset);
    if (fd < 0 || bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof address) != 0) Fail("open a sink");
  }

  void Serve() {
    if (fd < 0) return;
    char buffer[8192];
    sockaddr_in from{};
    socklen_t length = sizeof from;
    const auto count = recvfrom(fd, buffer, sizeof buffer, 0, reinterpret_cast<sockaddr*>(&from), &length);
    if (count <= 0) return;
    received.emplace_back(buffer, static_cast<size_t>(count));
    std::istringstream request(received.back());
    std::string line, copied;
    if (!std::getline(request, line) || line.rfind("REGISTER ", 0) != 0) return;
    while (std::getline(request, line) && line != "\r") {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      for (const char* name : {"Via:", "From:", "To:", "Call-ID:", "CSeq:", "Contact:"}) {
        if (line.rfind(name, 0) != 0) continue;
        copied += line + (std::strcmp(name, "To:") == 0 ? ";tag=sink\r\n" : "\r\n");
      }
    }
    const auto reply = "SIP/2.0 200 OK\r\n" + copied + "Expires: 3600\r\nContent-Length: 0\r\n\r\n";
    sendto(fd, reply.data(), reply.size(), 0, reinterpret_cast<sockaddr*>(&from), length);
  }
};

Sink proxy;

// A fresh Core with the host registered, the virtual speaker chosen.
void StartGroup() {
  Call("shutdown");
  Call("setUserAgent", Map({{"name", String("LabPhone")}, {"version", String("1")}}));
  host = last_started;
  linphone_core_enable_ipv6(host, FALSE);
  linphone_core_enable_echo_cancellation(host, FALSE);
  registrar_reply = "SIP/2.0 200 OK\r\n";
  accept_calls = true;
  Register(HostAccount("sip:host@127.0.0.2", {}));
  Call("setAudioDevices", Map({{"outputId", String(DeviceId("speaker"))}}));
  events.clear();
}

double Number(const Value& value, const std::vector<const char*>& path) {
  const auto found = Get(value, path);
  return found && fl_value_get_type(found.get()) == FL_VALUE_TYPE_FLOAT ? fl_value_get_float(found.get())
                                                                       : std::nan("");
}

Value Statistics(const std::string& id) { return Call("getCallStatistics", Map({{"callId", String(id)}})); }

Value Headers(const std::vector<std::pair<const char*, Value>>& entries) { return Map(entries); }

// The text of all log events so far.
std::string LogText() {
  std::string text;
  for (const auto& event : events) {
    if (GetText(event, {"type"}) == "log") text += GetText(event, {"message"}) + "\n";
  }
  return text;
}

size_t Count(const std::string& text, const std::string& part) {
  size_t count = 0;
  for (auto at = text.find(part); at != std::string::npos; at = text.find(part, at + 1)) ++count;
  return count;
}

std::string RemoteHeader(LinphoneCall* call, const char* name) {
  const char* value = linphone_call_params_get_custom_header(linphone_call_get_remote_params(call), name);
  return value ? value : "<none>";
}

Value Header(const std::string& id, const char* name) {
  return Call("getCallHeader", Map({{"callId", String(id)}, {"name", String(name)}}));
}

std::string HeaderText(const std::string& id, const char* name) {
  const auto value = Header(id, name);
  return fl_value_get_type(value.get()) == FL_VALUE_TYPE_STRING ? fl_value_get_string(value.get()) : "<none>";
}

std::string peer_digits;
void OnDigit(LinphoneCore*, LinphoneCall*, int digit) { peer_digits += static_cast<char>(digit); }

void TestCapabilities() {
  const auto capabilities = Show(Call("getManagedCapabilities"));
  for (const char* name : {"conferenceSpeakers", "audioLevels", "logs", "mediaEncryption", "turn",
                           "accountRouting", "callHeaders", "audioProcessing", "callSpeaker", "dtmfMode",
                           "tlsPolicy", "callAudioDevices"}) {
    Check(capabilities.find(name) != std::string::npos, std::string("capability ") + name);
  }
  Check(capabilities.find("audioFaults") == std::string::npos, "audio faults are for Windows only");
}

// outboundProxy and the extra REGISTER headers.
void TestRouting() {
  Unregister();
  const std::string identity = "sip:host@127.0.0.2";
  for (const char* name : {"From", "contact", "m", "Authorization", "Bad Name", "X:Y"}) {
    CheckError("register", HostAccount(identity, {{"headers", Headers({{name, String("x")}})}}),
               "INVALID_ARGUMENT", std::string("refuse the REGISTER header ") + name);
  }
  CheckError("register", HostAccount(identity, {{"headers", Headers({{"X-A", String("a\r\nVia: b")}})}}),
             "INVALID_ARGUMENT", "refuse a header value with a line break");
  CheckError("addAccount", HostAccount(identity, {{"outboundProxy", String("127.0.0.4")}}), "INVALID_ARGUMENT",
             "refuse a proxy that is no SIP URI");
  CheckError("addAccount", HostAccount(identity, {{"outboundProxy", String("sips:127.0.0.4")}}), "INVALID_ARGUMENT",
             "refuse a SIPS proxy without TLS transport");
  Check(fl_value_get_length(Call("getAccounts").get()) == 0, "which add nothing");

  proxy.Open(3, 25095);
  const int direct = register_count;
  events.clear();
  Call("register", HostAccount(identity, {{"outboundProxy", String("sip:127.0.0.4:25095")},
                                          {"headers", Headers({{"X-Trace", String("abc 123")},
                                                               {"X-Empty", String("")}})}}));
  WaitEvent("registration", "Ok");
  Check(!proxy.received.empty() && register_count == direct, "the REGISTER goes to the outbound proxy");
  const auto& sent = proxy.received.front();
  std::printf("    %s\n    %s\n    %s\n", sent.substr(0, sent.find("\r\n")).c_str(), Line(sent, "X-Trace").c_str(),
              Line(sent, "X-Empty").c_str());
  Check(sent.rfind("REGISTER sip:127.0.0.2 ", 0) == 0, "for the identity's domain");
  Check(Line(sent, "X-Trace") == "X-Trace: abc 123", "with the extra header");
  const size_t before = proxy.received.size();
  Call("refreshRegistration");
  Check(Eventually([&] { return proxy.received.size() > before; }) &&
            Line(proxy.received.back(), "X-Trace") == "X-Trace: abc 123",
        "a refresh carries it again");
  Unregister();
  Register(HostAccount(identity, {}));
  Check(last_register.find("X-Trace") == std::string::npos, "another account has no extra header");
}

void TestResultMessage() {
  auto& anna = peers[0];
  accept_calls = false;
  events.clear();
  Dial(anna);
  WaitEvent("call", "OutgoingRinging", anna.id);
  linphone_call_decline(PeerCall(anna), LinphoneReasonBusy);
  const auto failed = WaitEvent("call", "Error", anna.id);
  std::printf("    %s\n", Show(Get(failed, {"details", "result"})).c_str());
  Check(GetText(failed, {"details", "result", "message"}) == "Busy here", "a failed call tells the phrase");
  WaitEvent("call", "Released", anna.id);
  const auto ended = Take();
  Check(!ended.empty() && GetText(ended.back(), {"result", "message"}) == "Busy here",
        "and so does the ended call");
  accept_calls = true;

  Unregister();
  registrar_reply = "SIP/2.0 403 Go away\r\n";
  events.clear();
  Call("register", HostAccount("sip:host@127.0.0.2", {}));
  const auto refused = WaitEvent("registration", "Failed");
  Check(GetText(refused, {"result", "message"}) == "Go away", "a refused registration tells the server's words");
  const auto rows = Call("getAccounts");
  Check(Show(rows).find("message: Go away") != std::string::npos, "getAccounts too");
  Unregister();
  registrar_reply = "SIP/2.0 200 OK\r\n";
  Register(HostAccount("sip:host@127.0.0.2", {}));
}

void TestCallHeaders() {
  auto& anna = peers[0];
  const auto uri = "sip:anna@127.0.0.1:" + std::to_string(anna.port);
  for (const char* name : {"To", "Call-ID", "v", "Content-Type", "a b"}) {
    CheckError("dialCall", Map({{"uri", String(uri)}, {"headers", Headers({{name, String("x")}})}}),
               "INVALID_ARGUMENT", std::string("refuse the call header ") + name);
  }
  CheckError("dialCall", Map({{"uri", String(uri)}, {"headers", Headers({{"X-A", String("a\nb")}})}}),
             "INVALID_ARGUMENT", "refuse a call header value with a line break");
  accept_calls = false;
  events.clear();
  anna.id = fl_value_get_string(
      Call("dialCall", Map({{"uri", String(uri)},
                            {"headers", Headers({{"X-Token", String("t-1")}, {"X-Empty", String("")}})}}))
          .get());
  WaitEvent("call", "OutgoingRinging", anna.id);
  auto* incoming = PeerCall(anna);
  std::printf("    far end: X-Token '%s', X-Empty '%s'\n", RemoteHeader(incoming, "X-Token").c_str(),
              RemoteHeader(incoming, "X-Empty").c_str());
  Check(RemoteHeader(incoming, "X-Token") == "t-1", "the INVITE carries the call header");
  auto* params = linphone_core_create_call_params(anna.core, incoming);
  linphone_call_params_add_custom_header(params, "X-Answer", "yes");
  linphone_call_accept_with_params(incoming, params);
  linphone_call_params_unref(params);
  accept_calls = true;
  WaitEvent("call", "StreamsRunning", anna.id);
  Check(HeaderText(anna.id, "X-Answer") == "yes" && HeaderText(anna.id, "x-answer") == "yes",
        "a header of the answer can be read, by any case");
  Check(HeaderText(anna.id, "X-Nothing") == "<none>", "a missing header is null");
  for (const char* name : {"From", "To", "Contact", "User-Agent", "Server", "Call-ID", "Allow", "Content-Type"}) {
    std::printf("    answer %s: %s\n", name, HeaderText(anna.id, name).c_str());
  }
  CheckError("getCallHeader", Map({{"callId", String(anna.id)}, {"name", String("a b")}}), "INVALID_ARGUMENT",
             "refuse a bad header name");
  CheckError("getCallHeader", Map({{"callId", String("nothing")}, {"name", String("X-A")}}), "NO_CALL",
             "a header of an unknown call");
  HangUp(anna.id);

  events.clear();
  params = linphone_core_create_call_params(anna.core, nullptr);
  linphone_call_params_add_custom_header(params, "X-Caller", "from anna");
  auto* address = linphone_factory_create_address(linphone_factory_get(), "sip:host@127.0.0.1:5060");
  auto* call = linphone_call_ref(linphone_core_invite_address_with_params(anna.core, address, params));
  linphone_address_unref(address);
  linphone_call_params_unref(params);
  const auto id = GetText(WaitEvent("call", "IncomingReceived"), {"callId"});
  Check(HeaderText(id, "X-Caller") == "from anna", "a header of an incoming INVITE can be read");
  std::printf("    invite From: %s\n    invite User-Agent: %s\n", HeaderText(id, "From").c_str(),
              HeaderText(id, "User-Agent").c_str());
  Call("rejectCall", Map({{"callId", String(id)}}));
  WaitEvent("call", "Released", id);
  linphone_call_unref(call);
  Pump(300);
}

void TestLogs() {
  Unregister();
  if (registrars[0].fd < 0) registrars[0].Open(1);
  registrars[0].passwords["alice"] = "first-secret";
  const auto mask = [] {
    std::vector<unsigned> masks;
    for (const char* domain : {"liblinphone", "belle-sip", "mediastreamer", "ortp", "bctbx"}) {
      masks.push_back(bctbx_get_log_level_mask(domain));
    }
    return masks;
  };
  const auto before = mask();
  CheckError("setLogLevel", Map({{"level", String("trace")}}), "INVALID_ARGUMENT", "an unknown log level");
  events.clear();
  Pump(300);
  Check(LogText().empty(), "no logs by default");
  Call("setLogLevel", Map({{"level", String("debug")}}));
  const auto id = Add(Account("alice", 0, "alice", "first-secret"));
  WaitRegistration(id, "Ok", "a challenged registration with logs on");
  Pump(500);
  const auto text = LogText();
  Value entry;
  for (const auto& event : events) {
    if (GetText(event, {"type"}) == "log") {
      entry = event;
      break;
    }
  }
  Check(entry && !Get(entry, {"kind"}) && !GetText(entry, {"level"}).empty() && GetInt(entry, {"timeMs"}) > 0,
        "log entries have a level and a time, and no kind");
  Check(Count(text, "REGISTER sip:127.0.0.2") > 0, "they hold the SIP messages");
  Check(Count(text, "Authorization:<removed>") > 0 && text.find("response=\"") == std::string::npos,
        "without the Authorization values");
  Call("setLogLevel");
  events.clear();
  Call("refreshRegistration");
  Pump(1500);
  Check(LogText().empty(), "off means off");
  Check(mask() == before, "and the SDK's log masks are as before");
  Call("removeAccount", AccountArg(id));
  Check(Eventually([] { return Accounts().empty(); }), "remove the digest account");
  Register(HostAccount("sip:host@127.0.0.2", {}));
}

void TestDtmfAndEncryption() {
  auto& anna = peers[0];
  auto* digits = linphone_factory_create_core_cbs(linphone_factory_get());
  linphone_core_cbs_set_dtmf_received(digits, &OnDigit);
  linphone_core_add_callbacks(anna.core, digits);
  CheckError("setDtmfMode", Map({{"mode", String("inband")}}), "INVALID_ARGUMENT", "an unknown DTMF mode");
  Call("setLogLevel", Map({{"level", String("info")}}));
  const auto press = [&](const char* mode, const char* digit) {
    Call("setDtmfMode", Map({{"mode", String(mode)}}));
    DialAndWait(anna);
    events.clear();
    peer_digits.clear();
    Call("sendDtmf", Map({{"callId", String(anna.id)}, {"tone", String(digit)}}));
    Check(Eventually([&] { return peer_digits.find(digit) != std::string::npos; }),
          std::string(mode) + " reaches the far end");
    Pump(500);
    const auto infos = Count(LogText(), "INFO sip:");
    HangUp(anna.id);
    return infos;
  };
  Check(press("sipInfo", "5") > 0, "as a SIP INFO");
  Check(press("rfc4733", "7") == 0, "in the media, without a SIP INFO");
  linphone_core_remove_callbacks(anna.core, digits);
  linphone_core_cbs_unref(digits);

  for (const auto& [encryption, mandatory] : std::vector<std::pair<const char*, bool>>{
           {"zrtp", false}, {"none", true}, {"aes", false}}) {
    CheckError("setMediaEncryption", Map({{"encryption", String(encryption)}, {"mandatory", Bool(mandatory)}}),
               "INVALID_ARGUMENT", std::string("refuse the encryption ") + encryption);
  }
  linphone_core_set_user_certificates_path(anna.core, work.c_str());
  for (const auto& [encryption, expected, profile, mandatory] :
       std::vector<std::tuple<const char*, LinphoneMediaEncryption, const char*, bool>>{
           {"srtp", LinphoneMediaEncryptionSRTP, "RTP/SAVP ", true},
           {"dtlsSrtp", LinphoneMediaEncryptionDTLS, "UDP/TLS/RTP/SAVP", false},
           {"none", LinphoneMediaEncryptionNone, "RTP/AVP", false}}) {
    Call("setMediaEncryption", Map({{"encryption", String(encryption)}, {"mandatory", Bool(mandatory)}}));
    events.clear();
    DialAndWait(anna);
    const bool reported =
        Eventually([&] { return GetText(Statistics(anna.id), {"mediaEncryption"}) == encryption; });
    if (!reported) {
      std::printf("    %s\n", Show(Statistics(anna.id)).c_str());
      std::istringstream lines(LogText());
      for (std::string line; std::getline(lines, line);) {
        if (line.find("DTLS") != std::string::npos || line.find("dtls") != std::string::npos ||
            line.find("ertificate") != std::string::npos) {
          std::printf("    %s\n", line.c_str());
        }
      }
    }
    Check(reported,
          std::string("statistics say ") + encryption);
    Check(Eventually([&] {
            return linphone_call_params_get_media_encryption(linphone_call_get_current_params(PeerCall(anna))) ==
                   expected;
          }),
          "and so does the far end");
    Pump(500);
    Check(Count(LogText(), profile) > 0, std::string("the SDP offers ") + profile);
    CheckPeer(anna, kHostTone, true, "audio arrives");
    HangUp(anna.id);
  }
  Call("setLogLevel");
  // A mandatory encryption ends a call that the other side cannot encrypt.
  Check(linphone_core_is_media_encryption_mandatory(host) == FALSE, "nothing is mandatory at the end");
}

void TestSignalling() {
  StartGroup();
  TestCapabilities();
  TestRouting();
  TestResultMessage();
  TestCallHeaders();
  TestLogs();
  TestDtmfAndEncryption();
}

// --- Audio -------------------------------------------------------------------

// The level of one tone on an output, after a settling time.
double Played(Output& output, double frequency) {
  Pump(700);
  output.Mark();
  Pump(1500);
  return ToneLevel(output.Samples(), frequency, 16000);
}

void TestLevelsAndSpeaker() {
  auto& anna = peers[0];
  const std::string recording = work + "/speaker-muted.wav";
  events.clear();
  const auto uri = "sip:anna@127.0.0.1:" + std::to_string(anna.port);
  anna.id = fl_value_get_string(
      Call("dialCall", Map({{"uri", String(uri)}, {"recordFilePath", String(recording)}})).get());
  WaitEvent("call", "StreamsRunning", anna.id);
  Pump(2000);
  auto statistics = Statistics(anna.id);
  std::printf("    %s\n", Show(statistics).c_str());
  const double received = Number(statistics, {"receivedLevelDb"}), sent = Number(statistics, {"sentLevelDb"});
  Check(received > -35 && received < 0 && sent > -35 && sent < 0, "levels of both directions in dBm0");
  Check(Eventually([&] { return Number(Statistics(anna.id), {"quality"}) >= 0; }) &&
            Number(Statistics(anna.id), {"quality"}) <= 5,
        "a quality from 0 to 5");
  Check(GetText(statistics, {"mediaEncryption"}) == "none", "and no encryption");

  const double heard = Played(speaker, anna.tone);
  Check(heard > 1000, "anna is audible");
  const auto silence = [&](bool muted) {
    return Map({{"callId", String(anna.id)}, {"muted", Bool(muted)}});
  };
  CheckError("setCallSpeakerMuted", Map({{"callId", String("nothing")}, {"muted", Bool(true)}}), "NO_CALL",
             "silence an unknown call");
  Call("startRecording", Map({{"callId", String(anna.id)}, {"filePath", String(recording)}}));
  Call("setCallSpeakerMuted", silence(true));
  Check(GetBool(Row(anna.id), {"speakerMuted"}) == 1, "the call says its speaker is muted");
  const double muted = Played(speaker, anna.tone);
  std::printf("    speaker: %.0f, muted %.0f\n", heard, muted);
  Check(muted < 100, "anna is silent here");
  CheckPeer(anna, kHostTone, true, "and still hears the host");
  Call("stopRecording", Map({{"callId", String(anna.id)}}));
  {
    std::ifstream file(recording, std::ios::binary);
    const auto rate = linphone_sdk_flutter::ReadWavSampleRate(file);
    if (!rate) Fail("read the recording");
    std::printf("    recording while muted (last second): anna %.0f, host %.0f\n",
                Level(recording, anna.tone, static_cast<uint32_t>(*rate)),
                Level(recording, kHostTone, static_cast<uint32_t>(*rate)));
  }
  Call("setSpeakerGain", Map({{"decibels", Float(-6)}}));
  Check(Played(speaker, anna.tone) < 100 && GetBool(Row(anna.id), {"speakerMuted"}) == 1,
        "a new speaker gain keeps it muted");
  Call("holdCall", Map({{"callId", String(anna.id)}}));
  WaitEvent("call", "Paused", anna.id);
  Check(!Get(Statistics(anna.id), {"receivedLevelDb"}) && !Get(Statistics(anna.id), {"sentLevelDb"}),
        "a held call has no levels");
  Call("resumeCall", Map({{"callId", String(anna.id)}}));
  Check(Eventually([&] { return InState(anna.id, "StreamsRunning"); }), "resume");
  Check(Played(speaker, anna.tone) < 100, "still muted after hold and resume");
  Call("setSpeakerGain", Map({{"decibels", Float(0)}}));
  Call("setCallSpeakerMuted", silence(false));
  Pump(2000);
  const double again = Played(speaker, anna.tone);
  std::printf("    speaker after a long mute: %.0f\n", again);
  Check(again > heard * 0.7 && GetBool(Row(anna.id), {"speakerMuted"}) == 0, "unmuting restores it");

  // The speaker gain.
  CheckError("setSpeakerGain", Map({{"decibels", Float(NAN)}}), "INVALID_ARGUMENT", "a gain must be finite");
  Call("setSpeakerGain", Map({{"decibels", Float(-6)}}));
  const double quiet = Played(speaker, anna.tone);
  std::printf("    speaker %.0f, with -6 dB %.0f\n", again, quiet);
  Check(quiet > again * 0.15 && quiet < again * 0.7, "the speaker gain changes a running call");
  HangUp(anna.id);
  DialAndWait(anna);
  const double next = Played(speaker, anna.tone);
  std::printf("    next call %.0f, received level %.1f\n", next, Number(Statistics(anna.id), {"receivedLevelDb"}));
  Check(next > again * 0.15 && next < again * 0.7, "and stays for the next one");
  Call("setSpeakerGain", Map({{"decibels", Float(0)}}));
  HangUp(anna.id);
}

void TestCallDevices() {
  auto &anna = peers[0], &ben = peers[1];
  DialAndWait(anna);
  CheckError("setAudioDevices", Map({{"callId", String("nothing")}, {"outputId", String(DeviceId("bell"))}}),
             "NO_CALL", "devices of an unknown call");
  Call("setAudioDevices", Map({{"callId", String(anna.id)}, {"outputId", String(DeviceId("bell"))}}));
  Check(Played(bell, anna.tone) > 1000 && Played(speaker, anna.tone) < 100, "only that call moves");
  Check(GetText(Row(anna.id), {"details", "outputDeviceId"}) == DeviceId("bell"), "and says so");
  Call("holdCall", Map({{"callId", String(anna.id)}}));
  WaitEvent("call", "Paused", anna.id);
  DialAndWait(ben);
  Check(Played(speaker, ben.tone) > 1000 && Played(bell, ben.tone) < 100, "a later call keeps the devices");
  HangUp(ben.id);
  Call("resumeCall", Map({{"callId", String(anna.id)}}));
  Check(Eventually([&] { return InState(anna.id, "StreamsRunning"); }), "resume");
  Check(Played(bell, anna.tone) > 1000, "and the first call keeps its own");
  HangUp(anna.id);
}

void TestSpeakers() {
  auto &anna = peers[0], &ben = peers[1];
  DialAndWait(anna);
  DialAndWait(ben);
  // A muted speaker would silence that peer for the others. anna is held.
  Call("setCallSpeakerMuted", Map({{"callId", String(ben.id)}, {"muted", Bool(true)}}));
  Call("setCallSpeakerMuted", Map({{"callId", String(anna.id)}, {"muted", Bool(true)}}));
  const auto id = Merge();
  CheckPeer(anna, ben.tone, true, "merging clears a speaker mute");
  CheckPeer(ben, anna.tone, true, "also for a held call");
  Check(GetBool(Row(ben.id), {"speakerMuted"}) == 0 && GetBool(Row(anna.id), {"speakerMuted"}) == 0,
        "as the calls say");
  CheckError("setCallSpeakerMuted", Map({{"callId", String(ben.id)}, {"muted", Bool(true)}}),
             "INVALID_CALL_STATE", "a conference call has no own speaker mute");
  CheckError("setAudioDevices", Map({{"callId", String(ben.id)}, {"outputId", String(DeviceId("bell"))}}),
             "INVALID_CALL_STATE", "nor an own device");
  const auto speaking = [] { return Show(Get(Call("getConference"), {"speakingCallIds"})); };
  const auto local = [] { return GetBool(Call("getConference"), {"localSpeaking"}); };
  const auto has = [&](const Peer& peer) { return speaking().find(peer.id) != std::string::npos; };
  Check(Eventually([&] { return has(anna) && has(ben) && local() == 1; }), "everyone speaks");
  const auto legs = Call("getConferenceStatistics", Map({{"conferenceId", String(id)}}));
  std::printf("    %s\n", Show(Get(legs, {"legs"})).c_str());
  Check(Count(Show(legs), "receivedLevelDb") == 2 && Count(Show(legs), "sentLevelDb") == 0,
        "legs of the mixer have a received level only");
  events.clear();
  Pump(2000);
  const auto conference_events = [] {
    return std::count_if(events.begin(), events.end(),
                         [](const Value& event) { return GetText(event, {"kind"}) == "conference"; });
  };
  Check(conference_events() == 0, "no event while nothing changes");
  linphone_call_set_microphone_muted(PeerCall(ben), TRUE);
  const auto start = std::chrono::steady_clock::now();
  Check(Eventually([&] { return has(anna) && !has(ben); }), "ben falls silent");
  std::printf("    after %lld ms\n", static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(
                                             std::chrono::steady_clock::now() - start)
                                             .count()));
  Check(conference_events() == 1, "with one event");
  linphone_call_set_microphone_muted(PeerCall(ben), FALSE);
  Check(Eventually([&] { return has(ben); }), "and speaks again");
  const auto member = Map({{"conferenceId", String(id)}, {"muted", Bool(true)}});
  Call("setConferenceMicrophoneMuted", member);
  Check(local() == 0, "a muted user does not speak");
  Call("setConferenceMicrophoneMuted", Map({{"conferenceId", String(id)}, {"muted", Bool(false)}}));
  Check(Eventually([&] { return local() == 1; }), "unmuted again");

  // The summary's fault counter reads the same log lines, whatever the logs do.
  const auto cuts = [] { return GetInt(Call("getConferenceAudioSummary"), {"mixerCuts"}); };
  const auto fault = [] {
    bctbx_log("mediastreamer", BCTBX_LOG_WARNING, "Too much data in channel 1, 40 ms in excess dropped");
  };
  for (const char* level : {"error", "debug", ""}) {
    if (*level) Call("setLogLevel", Map({{"level", String(level)}}));
    else Call("setLogLevel");
    const auto counted = cuts();
    fault();
    Check(cuts() == counted + 1, std::string("faults are counted with logs '") + level + "'");
  }
  const double mixed = Played(speaker, anna.tone);
  Call("setSpeakerGain", Map({{"decibels", Float(-6)}}));
  Pump(2000);
  const double quieter = Played(speaker, anna.tone);
  std::printf("    conference at the speaker %.0f, with -6 dB %.0f\n", mixed, quieter);
  Check(quieter > mixed * 0.15 && quieter < mixed * 0.7, "the speaker gain changes a running conference");
  Check(GetBool(Call("getConference"), {"joined"}) == 1, "which stays joined");
  Call("setSpeakerGain", Map({{"decibels", Float(0)}}));

  Call("leaveConference", Map({{"conferenceId", String(id)}}));
  Check(local() == 0, "nor one who left");
  Call("endConference", Map({{"conferenceId", String(id)}}));
  if (!Eventually([] { return fl_value_get_length(Call("getCalls").get()) == 0; })) Fail("end the conference");
}

void TestProcessing() {
  auto& anna = peers[0];
  CheckError("setAudioProcessing", Map({}), "INVALID_ARGUMENT", "no audio processing setting");
  CheckError("setAudioProcessing", Map({{"automaticGain", Int(1)}}), "INVALID_ARGUMENT", "a number as a setting");
  const auto level = [&] {
    DialAndWait(anna);
    Pump(5000);  // Noise suppression takes a while to learn a steady sound.
    const double value = PeerLevel(anna, kHostTone);
    HangUp(anna.id);
    return value;
  };
  Call("setAudioProcessing", Map({{"noiseSuppression", Bool(false)}, {"automaticGain", Bool(false)}}));
  const double plain = level();
  Call("setAudioProcessing", Map({{"noiseSuppression", Bool(true)}}));
  Check(linphone_core_noise_suppression_enabled(host) && !linphone_core_agc_enabled(host) &&
            !linphone_core_echo_cancellation_enabled(host),
        "only the given setting changes");
  const double suppressed = level();
  Call("setAudioProcessing", Map({{"noiseSuppression", Bool(false)}, {"automaticGain", Bool(true)}}));
  Check(linphone_core_agc_enabled(host), "automatic gain is on");
  const double gained = level();
  std::printf("    steady host tone at the far end: plain %.0f, noise suppression %.0f, automatic gain %.0f\n",
              plain, suppressed, gained);
  Call("setAudioProcessing", Map({{"automaticGain", Bool(false)}, {"echoCancellation", Bool(true)}}));
  Check(linphone_core_echo_cancellation_enabled(host), "echo cancellation is on");
  Call("setAudioProcessing", Map({{"echoCancellation", Bool(false)}}));
}

void TestMedia() {
  StartGroup();
  TestLevelsAndSpeaker();
  TestCallDevices();
  TestSpeakers();
  TestProcessing();
}

// --- TURN and TLS ------------------------------------------------------------

std::string FileText(const std::string& path) {
  std::ifstream in(path);
  return {std::istreambuf_iterator<char>(in), {}};
}

void TestTurn() {
  auto& anna = peers[0];
  const auto turn = [](const std::vector<std::pair<const char*, Value>>& extra) {
    auto args = Map({{"iceEnabled", Bool(true)},
                     {"turnHost", String("127.0.0.7")},
                     {"turnPort", Int(25078)},
                     {"turnUsername", String("host")},
                     {"turnPassword", String("relay-secret")},
                     {"turnTransport", String("udp")}});
    for (const auto& [key, value] : extra) fl_value_set_string(args.get(), key, value.get());
    return args;
  };
  CheckError("setNatPolicy", turn({{"iceEnabled", Bool(false)}}), "INVALID_ARGUMENT", "TURN without ICE");
  CheckError("setNatPolicy", turn({{"stunServer", String("stun.example.test")}}), "INVALID_ARGUMENT",
             "STUN and TURN at once");
  CheckError("setNatPolicy", turn({{"turnPort", Int(70000)}}), "INVALID_ARGUMENT", "a bad port");
  CheckError("setNatPolicy", turn({{"turnTransport", String("sctp")}}), "INVALID_ARGUMENT", "a bad transport");
  CheckError("setNatPolicy", turn({{"turnPassword", String("")}}), "INVALID_ARGUMENT", "no password");
  const int credentials = Credentials();
  // The same login as the SIP account, with another password.
  Call("setNatPolicy", turn({}));
  Check(Credentials() == credentials + 1, "the TURN credential is added");
  Call("setNatPolicy", turn({}));
  Check(Credentials() == credentials + 1, "once");
  DialAndWait(anna);
  const auto log = FileText(work + "/turn.log");
  std::printf("    TURN server: %s", log.c_str());
  Check(log.find("allocated host") != std::string::npos && log.find("refused") == std::string::npos,
        "the call allocates a relay with the TURN password");
  HangUp(anna.id);
  Call("setNatPolicy", Map({{"iceEnabled", Bool(false)}}));
  Check(Credentials() == credentials && !linphone_nat_policy_turn_enabled(linphone_core_get_nat_policy(host)),
        "a new policy removes the credential");
  // The SIP account still registers with its own password.
  if (registrars[1].fd < 0) registrars[1].Open(2);
  registrars[1].passwords["host"] = "sip-secret";
  Call("setNatPolicy", turn({}));
  events.clear();
  const auto id = Add(Account("host", 1, "host", "sip-secret"));
  WaitRegistration(id, "Ok", "a SIP login with the same name keeps its password");
  // Its credential has the registrar's realm now, and the TURN one must still win.
  Call("setNatPolicy", turn({}));
  const size_t answered = FileText(work + "/turn.log").size();
  // From the account that calls directly; the new one routes through its registrar.
  const auto own = GetText(Accounts().front(), {"id"});
  anna.id = fl_value_get_string(Call("dialCall", Map({{"uri", String("sip:anna@127.0.0.1:" + std::to_string(anna.port))},
                                                      {"accountId", String(own)}})).get());
  Check(Eventually([&] { return InState(anna.id, "StreamsRunning"); }), "the call runs");
  Pump(2000);
  const auto later = FileText(work + "/turn.log").substr(answered);
  std::printf("    TURN server: %s", later.c_str());
  Check(later.find("allocated host") != std::string::npos && later.find("refused") == std::string::npos,
        "a challenged SIP account does not take the TURN password's place");
  HangUp(anna.id);
  Call("removeAccount", AccountArg(id));
  Check(Eventually([] { return Accounts().size() == 1; }), "remove it");
  Call("shutdown");
}

void TestTls() {
  StartGroup();
  Unregister();
  const std::string ca = work + "/ca.pem";
  CheckError("setTlsPolicy", Map({{"verifyServer", Bool(true)}, {"rootCertificatesPath", String("ca.pem")}}),
             "INVALID_ARGUMENT", "a relative certificate file");
  CheckError("setTlsPolicy", Map({{"verifyServer", Bool(true)}, {"rootCertificatesPath", String(work + "/no.pem")}}),
             "INVALID_ARGUMENT", "a missing certificate file");
  CheckError("setTlsPolicy", Map({}), "INVALID_ARGUMENT", "no verifyServer");
  const std::string original = linphone_core_get_root_ca(host) ? linphone_core_get_root_ca(host) : "";
  const auto attempt = [](const std::string& server, const char* expected, const std::string& what) {
    events.clear();
    const auto id = Add(Map({{"identity", String("sip:host@" + server)},
                             {"registrar", String("sip:" + server + ":25061")},
                             {"username", String("host")},
                             {"password", String("unused")},
                             {"transport", String("tls")}}));
    WaitRegistration(id, expected, what);
    Call("removeAccount", AccountArg(id));
    Check(Eventually([] { return Accounts().empty(); }), "remove the TLS account");
    Pump(300);
  };
  const auto policy = [](const std::string& path, bool verify) {
    auto args = Map({{"verifyServer", Bool(verify)}});
    if (!path.empty()) fl_value_set_string_take(args.get(), "rootCertificatesPath", fl_value_new_string(path.c_str()));
    Call("setTlsPolicy", args);
  };
  attempt("localhost", "Failed", "an unknown CA is refused by default");
  policy(ca, true);
  attempt("localhost", "Ok", "the given CA is trusted for new connections");
  const auto connections = [] { return Count(FileText(work + "/tls.log"), "connection"); };
  std::printf("    connections so far: %zu\n", connections());
  policy("", true);
  Check(original == (linphone_core_get_root_ca(host) ? linphone_core_get_root_ca(host) : ""),
        "no file restores the default roots");
  // A new Core, so that no connection is left over.
  StartGroup();
  Unregister();
  attempt("localhost", "Failed", "which refuse the server again");
  policy("", false);
  attempt("localhost", "Ok", "verifyServer false accepts any certificate");
  StartGroup();
  Unregister();
  policy(ca, true);
  attempt("127.0.0.1", "Failed", "the name has to match as well");

  // How an existing registration gets a new policy.
  StartGroup();
  Unregister();
  events.clear();
  const auto id = Add(Map({{"identity", String("sip:host@localhost")},
                           {"registrar", String("sip:localhost:25061")},
                           {"username", String("host")},
                           {"password", String("unused")},
                           {"transport", String("tls")}}));
  WaitRegistration(id, "Failed", "an account that fails before the policy");
  policy(ca, true);
  events.clear();
  Call("refreshRegistration");
  WaitRegistration(id, "Ok", "refreshRegistration uses the new policy after a failure");
  Call("shutdown");
}

void TestNetwork() {
  StartGroup();
  TestTurn();
  TestTls();
}
