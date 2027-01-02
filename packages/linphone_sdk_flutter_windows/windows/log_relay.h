#ifndef LINPHONE_SDK_FLUTTER_LOG_RELAY_H_
#define LINPHONE_SDK_FLUTTER_LOG_RELAY_H_

#include <bctoolbox/logging.h>
#include <bctoolbox/port.h>

#include <atomic>
#include <chrono>
#include <cstdarg>
#include <cstring>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "sip_rules.h"

// Hands SDK log lines to the app and finds the audio device failures among
// them, shared by the Linux and Windows adapters. Keep both copies identical.
namespace linphone_sdk_flutter {

class LogRelay {
 public:
  LogRelay() = default;
  ~LogRelay() { Detach(); }
  LogRelay(const LogRelay&) = delete;
  LogRelay& operator=(const LogRelay&) = delete;

  // Like AudioFaultCounter: call this before the Core starts its media threads
  // and Detach after it stopped. Detach also turns the logs off.
  void Attach() {
    if (handler_) return;
    handler_ = bctbx_create_log_handler(
        OnLog, [](bctbx_log_handler_t* handler) { bctbx_free(handler); }, this);
    bctbx_add_log_handler(handler_);
  }

  void Detach() {
    SetLevel(std::nullopt);
    if (!handler_) return;
    bctbx_remove_log_handler(handler_);
    handler_ = nullptr;
    const std::lock_guard<std::mutex> lock(fault_mutex_);
    faults_.clear();
    throttle_ = {};
  }

  // No value turns the logs off. The SDK's own masks only ever gain levels, so
  // that the audio fault counter keeps seeing its lines, and are put back when
  // the logs go off.
  void SetLevel(std::optional<LogLevel> level) {
    if (!level) {
      level_ = -1;
      RestoreConsole();
      for (const auto& [domain, mask] : saved_) bctbx_set_log_level_mask(domain, mask);
      saved_.clear();
      queue_.Clear();
      return;
    }
    int wanted = BCTBX_LOG_FATAL | BCTBX_LOG_ERROR;
    if (*level >= LogLevel::kWarning) wanted |= BCTBX_LOG_WARNING;
    if (*level >= LogLevel::kInfo) wanted |= BCTBX_LOG_MESSAGE;
    if (*level >= LogLevel::kDebug) wanted |= BCTBX_LOG_DEBUG | BCTBX_LOG_TRACE;
    if (saved_.empty()) {
      // The domains of the SDK. Null stands for all others.
      for (const char* domain :
           {static_cast<const char*>(nullptr), "bctbx", "belle-sip", "ortp", "mediastreamer",
            "bzrtp", "tunnel", "lime", "liblinphone"}) {
        saved_.emplace_back(domain, static_cast<int>(bctbx_get_log_level_mask(domain)));
      }
    }
    QuietConsole();
    for (const auto& [domain, mask] : saved_) bctbx_set_log_level_mask(domain, mask | wanted);
    level_ = static_cast<int>(*level);
  }

  std::vector<LogEntry> TakeLogs(size_t max) { return queue_.Take(max); }

  std::vector<AudioFault> TakeAudioFaults() {
    const std::lock_guard<std::mutex> lock(fault_mutex_);
    return std::exchange(faults_, {});
  }

 private:
  // The SDK's console output would print the extra levels, with their secrets.
  // While the logs are on it keeps to the levels it had. An app that installed
  // its own output function keeps it, as that one cannot be put back.
  void QuietConsole() {
    const auto* handlers = bctbx_get_log_handlers();
    if (quiet_ || !handlers ||
        bctbx_log_handler_get_user_data(static_cast<const bctbx_log_handler_t*>(handlers->data)) !=
            reinterpret_cast<void*>(bctbx_logv_out)) {
      return;
    }
    console_mask_ = static_cast<int>(bctbx_get_log_level_mask(nullptr));
    bctbx_set_log_handler(OnConsole);
    quiet_ = true;
  }

  void RestoreConsole() {
    if (!quiet_) return;
    bctbx_set_log_handler(bctbx_logv_out);
    quiet_ = false;
  }

  static void OnConsole(const char* domain, BctbxLogLevel level, const char* format, va_list args) {
    if (level & console_mask_) bctbx_logv_out(domain, level, format, args);
  }

  // On any thread. Never log from here.
  static void OnLog(void* self, const char* domain, BctbxLogLevel level, const char* format,
                    va_list args) {
    auto* relay = static_cast<LogRelay*>(self);
    if (!format) return;
    const LogLevel kind = level >= BCTBX_LOG_ERROR     ? LogLevel::kError
                          : level >= BCTBX_LOG_WARNING ? LogLevel::kWarning
                          : level >= BCTBX_LOG_MESSAGE ? LogLevel::kInfo
                                                       : LogLevel::kDebug;
    const bool wanted = static_cast<int>(kind) <= relay->level_;
    const bool device = std::strncmp(format, "mswasapi: ", 10) == 0;
    if (!wanted && !device) return;
    // Not vsnprintf: the SDK's headers redefine it on Windows.
    char* line = bctbx_strdup_vprintf(format, args);
    if (!line) return;
    const auto now = std::chrono::duration_cast<std::chrono::milliseconds>(
                         std::chrono::system_clock::now().time_since_epoch())
                         .count();
    if (device) {
      if (const auto fault = ParseAudioFault(line)) relay->AddFault(*fault);
    }
    if (wanted) {
      relay->queue_.Push({kind, domain ? CleanUtf8(domain) : std::string(),
                          CleanUtf8(RedactLog(line)), static_cast<int64_t>(now)});
    }
    bctbx_free(line);
  }

  void AddFault(const AudioFault& fault) {
    const auto now = std::chrono::duration_cast<std::chrono::milliseconds>(
                         std::chrono::steady_clock::now().time_since_epoch())
                         .count();
    const std::lock_guard<std::mutex> lock(fault_mutex_);
    if (throttle_.Allow(fault.input, static_cast<int64_t>(now))) faults_.push_back(fault);
  }

  bctbx_log_handler_t* handler_ = nullptr;
  std::atomic<int> level_{-1};  // The most verbose LogLevel wanted, or -1.
  std::vector<std::pair<const char*, int>> saved_;
  bool quiet_ = false;
  static inline std::atomic<int> console_mask_{0};
  LogQueue queue_;
  std::mutex fault_mutex_;
  std::vector<AudioFault> faults_;
  AudioFaultThrottle throttle_;
};

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_LOG_RELAY_H_
