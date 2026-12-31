// Loopback helpers for the programs here: checks, a minimal SIP registrar, test
// tones and plain SDK Cores that act as the other phones.
#ifndef LINPHONE_SDK_FLUTTER_TOOL_LOOPBACK_H_
#define LINPHONE_SDK_FLUTTER_TOOL_LOOPBACK_H_

#include <arpa/inet.h>
#include <linphone/core.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <functional>
#include <iterator>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

inline constexpr int kHostPort = 25060;
inline constexpr int kRegistrarPort = 25079;
inline constexpr double kHostTone = 1500;  // Played into the virtual host microphone.

[[noreturn]] inline void Fail(const std::string& what) {
  std::fflush(stdout);
  std::fprintf(stderr, "FAIL: %s\n", what.c_str());
  std::_Exit(1);
}

inline void Check(bool ok, const std::string& what) {
  if (!ok) Fail(what);
  std::printf("ok: %s\n", what.c_str());
  std::fflush(stdout);
}

inline std::string registrar_reply = "SIP/2.0 200 OK\r\n";  // Status line and extra headers.
inline std::string last_register;
inline int register_count = 0;

// Answers every REGISTER, so that the host account gets a contact address. It
// has its own loopback address: the SDK routes calls to the account domain through it.
inline void ServeRegistrar() {
  static const int fd = [] {
    const int value = socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_port = htons(kRegistrarPort);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK + 1);
    if (value < 0 || bind(value, reinterpret_cast<sockaddr*>(&address), sizeof address) != 0) {
      Fail("open the registrar port");
    }
    return value;
  }();
  char buffer[8192];
  sockaddr_in from{};
  socklen_t length = sizeof from;
  const auto count = recvfrom(fd, buffer, sizeof buffer, 0, reinterpret_cast<sockaddr*>(&from), &length);
  if (count <= 0) return;
  std::istringstream request(std::string(buffer, static_cast<size_t>(count)));
  std::string line, reply = registrar_reply;
  if (!std::getline(request, line) || line.rfind("REGISTER ", 0) != 0) return;
  last_register.assign(buffer, static_cast<size_t>(count));
  ++register_count;
  while (std::getline(request, line) && line != "\r") {
    for (const char* name : {"Via:", "From:", "To:", "Call-ID:", "CSeq:", "Contact:"}) {
      if (line.rfind(name, 0) != 0) continue;
      if (line.back() == '\r') line.pop_back();
      reply += line + (std::strcmp(name, "To:") == 0 ? ";tag=registrar\r\n" : "\r\n");
      break;
    }
  }
  reply += "Expires: 3600\r\nContent-Length: 0\r\n\r\n";
  sendto(fd, reply.data(), reply.size(), 0, reinterpret_cast<sockaddr*>(&from), length);
}

// Runs everything in this process that needs regular calls.
inline std::function<void()> iterate_cores;

inline void Pump(int milliseconds) {
  const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
  while (std::chrono::steady_clock::now() < end) {
    ServeRegistrar();
    iterate_cores();
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
}

inline bool Eventually(const std::function<bool()>& condition) {
  for (int i = 0; i < 600; ++i) {
    if (condition()) return true;
    Pump(20);
  }
  return false;
}

struct Tone {
  double frequency;
  int milliseconds;
};

// A mono PCM WAV file with these tones one after the other.
inline void WriteTones(const std::string& path, const std::vector<Tone>& tones, uint32_t rate = 16000,
                       uint16_t bits = 16) {
  uint32_t samples = 0;
  for (const auto& tone : tones) samples += rate / 100 * (tone.milliseconds / 10);
  const uint16_t bytes = bits / 8;
  std::ofstream out(path, std::ios::binary);
  const auto put32 = [&](uint32_t v) { out.write(reinterpret_cast<char*>(&v), 4); };
  const auto put16 = [&](uint16_t v) { out.write(reinterpret_cast<char*>(&v), 2); };
  out.write("RIFF", 4); put32(36 + samples * bytes); out.write("WAVEfmt ", 8);
  put32(16); put16(1); put16(1); put32(rate); put32(rate * bytes); put16(bytes); put16(bits);
  out.write("data", 4); put32(samples * bytes);
  for (const auto& tone : tones) {
    for (uint32_t i = 0; i < rate / 100 * (tone.milliseconds / 10); ++i) {
      const auto value = static_cast<int16_t>(6000 * std::sin(2 * M_PI * tone.frequency * i / rate));
      if (bits == 16) put16(static_cast<uint16_t>(value));
      else out.put(static_cast<char>(128 + value / 256));
    }
  }
}

inline void WriteTone(const std::string& path, double frequency) {
  WriteTones(path, {{frequency, 120000}});
}

// Average amplitude of one frequency.
inline double ToneLevel(const std::vector<int16_t>& samples, double frequency, uint32_t rate) {
  // Average short blocks: one dropped sample shifts the phase of a tone, which
  // would cancel it over a long block. Test tones are multiples of 20 Hz.
  const size_t block = rate / 20;
  double sum = 0;
  for (size_t start = 0; start + block <= samples.size(); start += block) {
    double re = 0, im = 0;
    for (size_t i = 0; i < block; ++i) {
      re += samples[start + i] * std::cos(2 * M_PI * frequency * i / rate);
      im += samples[start + i] * std::sin(2 * M_PI * frequency * i / rate);
    }
    sum += 2 * std::sqrt(re * re + im * im) / block;
  }
  return samples.size() < block ? 0 : sum / (samples.size() / block);
}

// Amplitude of one frequency in the last second of a mono 16-bit WAV that is
// still being written. The SDK fills in its header only when it is closed.
inline double Level(const std::string& path, double frequency, uint32_t rate) {
  std::ifstream in(path, std::ios::binary);
  std::vector<char> bytes((std::istreambuf_iterator<char>(in)), {});
  if (rate == 0 || bytes.size() < 44 + rate) return 0;
  const size_t count = std::min<size_t>(rate, (bytes.size() - 44) / 2);
  std::vector<int16_t> samples(count);
  std::memcpy(samples.data(), bytes.data() + (bytes.size() & ~size_t{1}) - count * 2, count * 2);
  return ToneLevel(samples, frequency, rate);
}

inline void OnPeerCall(LinphoneCore*, LinphoneCall* call, LinphoneCallState state, const char*) {
  if (state == LinphoneCallStateIncomingReceived) linphone_call_accept(call);
}

inline LinphoneCore* StartCore(int port, const std::string& identity) {
  auto* config = linphone_config_new_from_buffer(
      "[storage]\nuri=null\n[misc]\nconference_type=local\n[sip]\nverify_server_certs=0\n");
  auto* core = linphone_factory_create_core_with_config_3(linphone_factory_get(), config, nullptr);
  linphone_config_unref(config);
  auto* transports = linphone_factory_create_transports(linphone_factory_get());
  linphone_transports_set_udp_port(transports, port);
  linphone_transports_set_tcp_port(transports, 0);
  linphone_transports_set_tls_port(transports, 0);
  linphone_core_set_transports(core, transports);
  linphone_transports_unref(transports);
  linphone_core_enable_ipv6(core, FALSE);
  linphone_core_set_primary_contact(core, identity.c_str());
  // Cores must not share audio ports, or they receive each other's packets.
  const int audio = 20000 + (port - kHostPort) * 200;
  linphone_core_set_audio_port_range(core, audio, audio + 198);
  linphone_core_enable_video_capture(core, FALSE);
  linphone_core_enable_video_display(core, FALSE);
  linphone_core_set_ring(core, nullptr);
  // Tones are judged by level, so keep the echo canceller from changing them.
  linphone_core_enable_echo_cancellation(core, FALSE);
  if (linphone_core_start(core) != 0) Fail("start Core");
  return core;
}

#endif  // LINPHONE_SDK_FLUTTER_TOOL_LOOPBACK_H_
