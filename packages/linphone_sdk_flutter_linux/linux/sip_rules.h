#ifndef LINPHONE_SDK_FLUTTER_SIP_RULES_H_
#define LINPHONE_SDK_FLUTTER_SIP_RULES_H_

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

// Text and timing rules of the Linux and Windows adapters that need no SDK.
// Keep both copies identical.
namespace linphone_sdk_flutter {

inline char AsciiLower(char c) {
  return c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c;
}

// Where `lowercase` first appears at or after `from`, without regard to case.
inline size_t FindIgnoreCase(std::string_view text, std::string_view lowercase, size_t from = 0) {
  if (from > text.size()) return std::string_view::npos;
  const auto found =
      std::search(text.begin() + static_cast<std::ptrdiff_t>(from), text.end(), lowercase.begin(),
                  lowercase.end(), [](char a, char b) { return AsciiLower(a) == b; });
  return found == text.end() ? std::string_view::npos
                             : static_cast<size_t>(found - text.begin());
}

// The text as valid UTF-8, which the platform channel needs. Every other byte
// and the zero byte become U+FFFD.
inline std::string CleanUtf8(std::string_view text) {
  std::string out;
  out.reserve(text.size());
  for (size_t i = 0; i < text.size();) {
    const auto first = static_cast<unsigned char>(text[i]);
    const size_t length = first < 0x80                    ? 1
                          : first >= 0xc2 && first < 0xe0 ? 2
                          : first >= 0xe0 && first < 0xf0 ? 3
                          : first >= 0xf0 && first < 0xf5 ? 4
                                                          : 0;
    bool valid = length != 0 && first != 0 && i + length <= text.size();
    for (size_t j = 1; valid && j < length; ++j) {
      valid = (static_cast<unsigned char>(text[i + j]) & 0xc0) == 0x80;
    }
    if (valid && length > 2) {
      // Overlong forms, surrogates and code points past U+10FFFF.
      const auto second = static_cast<unsigned char>(text[i + 1]);
      valid = !(first == 0xe0 && second < 0xa0) && !(first == 0xed && second >= 0xa0) &&
              !(first == 0xf0 && second < 0x90) && !(first == 0xf4 && second >= 0x90);
    }
    if (valid) {
      out.append(text.substr(i, length));
      i += length;
    } else {
      out += "\xef\xbf\xbd";
      ++i;
    }
  }
  return out;
}

// Takes the secrets out of SDK log text before it is handed on: the values of
// Authorization and Proxy-Authorization headers, with their continuation lines,
// and the keys of SDES a=crypto lines.
inline std::string RedactLog(std::string_view text) {
  constexpr std::string_view kRemoved = "<removed>";
  std::string out;
  out.reserve(text.size());
  bool continuation = false;
  for (size_t at = 0; at < text.size();) {
    size_t end = text.find('\n', at);
    end = end == std::string_view::npos ? text.size() : end + 1;
    const auto line = text.substr(at, end - at);
    at = end;
    const auto newline = line.find_first_of("\r\n");
    const auto ending = newline == std::string_view::npos ? std::string_view() : line.substr(newline);
    if (continuation && (line[0] == ' ' || line[0] == '\t')) continue;
    continuation = false;
    size_t cut = std::string_view::npos;
    for (auto name = FindIgnoreCase(line, "authorization"); name != std::string_view::npos;
         name = FindIgnoreCase(line, "authorization", name + 1)) {
      const auto colon = line.find_first_not_of(" \t", name + 13);
      if (colon != std::string_view::npos && line[colon] == ':') {
        cut = colon + 1;
        continuation = true;
        break;
      }
    }
    for (const std::string_view key : {std::string_view("a=crypto:"), std::string_view("inline:")}) {
      const auto found = FindIgnoreCase(line, key);
      if (found != std::string_view::npos) cut = std::min(cut, found + key.size());
    }
    if (cut == std::string_view::npos) {
      out.append(line);
      continue;
    }
    out.append(line.substr(0, cut));
    out.append(kRemoved);
    out.append(ending);
  }
  return out;
}

struct AudioFault {
  bool input = false;
  std::string code;  // Windows error such as 0x8889000A, or empty.
};

// The lines with which the mswasapi plugin of SDK 5.5.49 reports that it could
// not open or start a device. It carries on with silence.
inline std::optional<AudioFault> ParseAudioFault(std::string_view line) {
  if (line.rfind("mswasapi: ", 0) != 0) return std::nullopt;
  static constexpr std::string_view kFailures[] = {
      "Could not initialize the MSWASAPI audio ",
      "Could not start MSWASAPI audio ",
      "Could not async activate the MSWASAPI audio ",
      "Could not activate the MSWASAPI audio ",
      "Could not get buffer size for the MSWASAPI audio ",
      "Could not get service from the MSWASAPI audio ",
      "Audio format not supported by the MSWASAPI audio ",
      "failed to initialize ",
  };
  for (const auto failure : kFailures) {
    const auto found = line.find(failure);
    if (found == std::string_view::npos) continue;
    const auto rest = line.substr(found + failure.size());
    AudioFault fault;
    if (rest.rfind("input", 0) == 0) {
      fault.input = true;
    } else if (rest.rfind("output", 0) != 0) {
      return std::nullopt;
    }
    const auto code = rest.find("[0x");
    if (code != std::string_view::npos) {
      const auto end = rest.find(']', code);
      if (end != std::string_view::npos) fault.code = rest.substr(code + 1, end - code - 1);
    }
    return fault;
  }
  return std::nullopt;
}

// At most one fault per direction in 30 seconds.
class AudioFaultThrottle {
 public:
  bool Allow(bool input, int64_t now_ms) {
    auto& last = last_[input ? 0 : 1];
    if (last && now_ms - *last < 30000) return false;
    last = now_ms;
    return true;
  }

 private:
  std::optional<int64_t> last_[2];
};

enum class LogLevel { kError, kWarning, kInfo, kDebug };

inline const char* LogLevelName(LogLevel level) {
  switch (level) {
    case LogLevel::kError: return "error";
    case LogLevel::kWarning: return "warning";
    case LogLevel::kInfo: return "info";
    case LogLevel::kDebug: return "debug";
  }
  return "debug";
}

inline std::optional<LogLevel> ParseLogLevel(std::string_view name) {
  for (const auto level : {LogLevel::kError, LogLevel::kWarning, LogLevel::kInfo, LogLevel::kDebug}) {
    if (name == LogLevelName(level)) return level;
  }
  return std::nullopt;
}

struct LogEntry {
  LogLevel level = LogLevel::kError;
  std::string domain, message;
  int64_t time_ms = 0;  // Milliseconds since 1970.
};

// Filled on SDK threads and emptied on the platform thread.
class LogQueue {
 public:
  static constexpr size_t kCapacity = 1000;

  void Push(LogEntry entry) {
    const std::lock_guard<std::mutex> lock(mutex_);
    entries_.push_back(std::move(entry));
    if (entries_.size() > kCapacity) {
      entries_.pop_front();
      ++dropped_;
    }
  }

  // The oldest entries. After a loss, the first one says how many are missing.
  std::vector<LogEntry> Take(size_t max) {
    const std::lock_guard<std::mutex> lock(mutex_);
    std::vector<LogEntry> batch;
    if (dropped_ > 0 && !entries_.empty()) {
      batch.push_back({LogLevel::kWarning, "linphone_sdk_flutter",
                       std::to_string(dropped_) + " log entries were dropped.",
                       entries_.front().time_ms});
      dropped_ = 0;
    }
    while (!entries_.empty() && batch.size() < max) {
      batch.push_back(std::move(entries_.front()));
      entries_.pop_front();
    }
    return batch;
  }

  void Clear() {
    const std::lock_guard<std::mutex> lock(mutex_);
    entries_.clear();
    dropped_ = 0;
  }

 private:
  std::mutex mutex_;
  std::deque<LogEntry> entries_;
  int64_t dropped_ = 0;
};

// An RFC 3261 token.
inline bool IsHeaderName(std::string_view name) {
  return !name.empty() && std::all_of(name.begin(), name.end(), [](char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
           std::string_view("-.!%*_+`'~").find(c) != std::string_view::npos;
  });
}

// Headers that the SIP stack writes itself, also by their compact names.
inline bool IsOwnedHeader(std::string_view name) {
  static constexpr std::string_view kOwned[] = {
      "from",          "to",           "via",          "contact",
      "call-id",       "cseq",         "route",        "record-route",
      "max-forwards",  "authorization", "proxy-authorization", "content-length",
      "content-type",  "expires",      "allow",        "supported",
      "require",       "f",            "t",            "v",
      "m",             "i",            "l",            "c",
      "k"};
  std::string lower(name);
  for (char& c : lower) c = AsciiLower(c);
  return std::find(std::begin(kOwned), std::end(kOwned), lower) != std::end(kOwned);
}

// No CR, LF or NUL, which would end the header.
inline bool IsOneLine(std::string_view value) {
  return value.find_first_of(std::string_view("\r\n\0", 3)) == std::string_view::npos;
}

// A header that an app may add to a request.
inline bool IsExtraHeader(std::string_view name, std::string_view value) {
  return IsHeaderName(name) && !IsOwnedHeader(name) && IsOneLine(value);
}

// A sip: or sips: URI without spaces, control characters and angle brackets.
inline bool IsProxyUri(std::string_view uri) {
  if (FindIgnoreCase(uri.substr(0, 4), "sip:") != 0 &&
      FindIgnoreCase(uri.substr(0, 5), "sips:") != 0) {
    return false;
  }
  return std::none_of(uri.begin(), uri.end(), [](char c) {
    const auto byte = static_cast<unsigned char>(c);
    return byte <= 0x20 || byte == 0x7f || c == '<' || c == '>';
  });
}

// A host name or an IPv4 address.
inline bool IsTurnHost(std::string_view host) {
  return !host.empty() && std::all_of(host.begin(), host.end(), [](char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
           c == '.' || c == '-';
  });
}

// Who speaks, from audio levels that are sampled every few hundred
// milliseconds: one loud sample starts it, and it ends after a quiet while.
template <typename Key>
class SpeakerDetector {
 public:
  static constexpr float kThresholdDbm0 = -35;
  static constexpr int64_t kHoldMs = 600;

  bool Update(const Key& key, float level_dbm0, int64_t now_ms) {
    if (level_dbm0 > kThresholdDbm0) {
      loud_[key] = now_ms;
      return true;
    }
    const auto found = loud_.find(key);
    if (found == loud_.end()) return false;
    if (now_ms - found->second < kHoldMs) return true;
    loud_.erase(found);
    return false;
  }

  void Forget(const Key& key) { loud_.erase(key); }
  void Clear() { loud_.clear(); }

 private:
  std::map<Key, int64_t> loud_;
};

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_SIP_RULES_H_
