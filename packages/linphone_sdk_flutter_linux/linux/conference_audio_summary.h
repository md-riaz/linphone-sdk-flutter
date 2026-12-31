#ifndef LINPHONE_SDK_FLUTTER_CONFERENCE_AUDIO_SUMMARY_H_
#define LINPHONE_SDK_FLUTTER_CONFERENCE_AUDIO_SUMMARY_H_

#include <bctoolbox/logging.h>
#include <bctoolbox/port.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdarg>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <optional>
#include <set>
#include <string>

#include "local_conference.h"

// Worst audio values of the last local conference, shared by the Linux and
// Windows adapters. Keep both copies identical.
namespace linphone_sdk_flutter {

// Counts mixer, jitter buffer and ticker faults. Liblinphone 5.5.49 reports
// them only as log lines, so this takes the numbers out and drops the text.
class AudioFaultCounter {
 public:
  struct Counts {
    int64_t mixer_cuts = 0, mixer_cut_ms = 0, jitter_buffer_resets = 0;
  };

  AudioFaultCounter() = default;
  ~AudioFaultCounter() { Detach(); }
  AudioFaultCounter(const AudioFaultCounter&) = delete;
  AudioFaultCounter& operator=(const AudioFaultCounter&) = delete;

  // The SDK does not lock its list of log handlers: call this before the Core
  // starts its media threads and Detach after it stopped. A handler of the
  // logging service would be simpler, but adding one there also silences the
  // process's default log output.
  void Attach() {
    if (handler_) return;
    handler_ = bctbx_create_log_handler(
        OnLog, [](bctbx_log_handler_t* handler) { bctbx_free(handler); }, this);
    bctbx_add_log_handler(handler_);
  }

  void Detach() {
    if (!handler_) return;
    bctbx_remove_log_handler(handler_);
    handler_ = nullptr;
  }

  // False when the process's log level hides the lines.
  static bool Visible() {
    return bctbx_log_level_enabled("mediastreamer", BCTBX_LOG_WARNING) &&
           bctbx_log_level_enabled("ortp", BCTBX_LOG_ERROR);
  }

  Counts Read() const { return {mixer_cuts_, mixer_cut_ms_, jitter_buffer_resets_}; }
  int64_t WorstTickerDelayMs() const { return worst_ticker_delay_ms_; }
  void ResetTickerDelay() { worst_ticker_delay_ms_ = 0; }

  // Media threads call this too.
  void Count(const char* line) {
    if (const char* cut = After(line, kMixerCut)) {
      const char* excess = std::strchr(cut, ',');
      if (!excess) return;
      ++mixer_cuts_;
      mixer_cut_ms_ += std::max(0L, std::strtol(excess + 1, nullptr, 10));
    } else if (After(line, kJitterReset)) {
      ++jitter_buffer_resets_;
    } else if (const char* delay = After(line, kTickerLate)) {
      const int64_t late = std::strtol(delay, nullptr, 10);
      int64_t worst = worst_ticker_delay_ms_;
      while (late > worst && !worst_ticker_delay_ms_.compare_exchange_weak(worst, late)) {
      }
    }
  }

 private:
  static constexpr char kMixerCut[] = "Too much data in channel ";
  static constexpr char kJitterReset[] = "Jitter buffer stays unconverged";
  static constexpr char kTickerLate[] = "We are late of ";

  static const char* After(const char* line, const char* text) {
    const char* found = std::strstr(line, text);
    return found ? found + std::strlen(text) : nullptr;
  }

  static void OnLog(void* self, const char*, BctbxLogLevel, const char* format, va_list args) {
    if (!format || !(After(format, kMixerCut) || After(format, kJitterReset) ||
                     After(format, kTickerLate))) {
      return;
    }
    // Not vsnprintf: the SDK's headers redefine it on Windows as a function that
    // can leave the text without its terminating zero.
    char* line = bctbx_strdup_vprintf(format, args);
    if (!line) return;
    static_cast<AudioFaultCounter*>(self)->Count(line);
    bctbx_free(line);
  }

  bctbx_log_handler_t* handler_ = nullptr;
  std::atomic<int64_t> mixer_cuts_{0}, mixer_cut_ms_{0}, jitter_buffer_resets_{0},
      worst_ticker_delay_ms_{0};
};

struct ConferenceAudioSummary {
  std::string conference_id;
  int64_t duration_ms = 0;
  int64_t leg_count = 0;
  std::optional<double> worst_loss_percent, worst_late_percent, worst_remote_loss_percent,
      worst_round_trip_ms, worst_jitter_buffer_ms;
  std::optional<int64_t> mixer_cuts, mixer_cut_ms, jitter_buffer_resets, worst_ticker_delay_ms;
};

// Call only on the thread that iterates the Core.
class ConferenceAudioMonitor {
 public:
  using Clock = std::chrono::steady_clock;

  void Attach() { faults_.Attach(); }

  void Detach() {
    faults_.Detach();
    summary_.reset();
    running_ = false;
  }

  // Call before the SDK creates the conference. The previous summary stays
  // until Commit, because the creation can still fail.
  void Prepare() {
    started_ = Clock::now();
    baseline_ = faults_.Read();
    faults_.ResetTickerDelay();
    visible_ = AudioFaultCounter::Visible();
  }

  void Commit(const std::string& conference_id) {
    summary_.emplace();
    summary_->conference_id = conference_id;
    legs_.clear();
    next_sample_ = started_ + kSampleInterval;
    running_ = true;
  }

  // Call IDs, because the SDK can reuse the address of an ended call.
  void AddLeg(const std::string& call_id) {
    if (running_) legs_.insert(call_id);
  }

  // True once a second while a conference is running.
  bool TakeSampleTurn() {
    const auto now = Clock::now();
    if (!running_ || now < next_sample_) return false;
    next_sample_ = now + kSampleInterval;
    return true;
  }

  void Sample(const LegStatistics& leg) {
    if (!running_) return;
    const auto worst = [](std::optional<double>& kept, const std::optional<double>& value) {
      if (value && (!kept || *value > *kept)) kept = value;
    };
    worst(summary_->worst_loss_percent, leg.loss_percent);
    worst(summary_->worst_late_percent, leg.late_percent);
    worst(summary_->worst_remote_loss_percent, leg.remote_loss_percent);
    worst(summary_->worst_round_trip_ms, leg.round_trip_ms);
    worst(summary_->worst_jitter_buffer_ms, leg.jitter_buffer_ms);
  }

  void End() {
    Update();
    running_ = false;
  }

  const std::optional<ConferenceAudioSummary>& Read() {
    Update();
    return summary_;
  }

 private:
  static constexpr auto kSampleInterval = std::chrono::seconds(1);

  void Update() {
    if (!running_) return;
    summary_->duration_ms =
        std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - started_).count();
    summary_->leg_count = static_cast<int64_t>(legs_.size());
    visible_ = visible_ && AudioFaultCounter::Visible();
    if (!visible_) {
      summary_->mixer_cuts = summary_->mixer_cut_ms = summary_->jitter_buffer_resets =
          summary_->worst_ticker_delay_ms = std::nullopt;
      return;
    }
    const auto faults = faults_.Read();
    summary_->mixer_cuts = faults.mixer_cuts - baseline_.mixer_cuts;
    summary_->mixer_cut_ms = faults.mixer_cut_ms - baseline_.mixer_cut_ms;
    summary_->jitter_buffer_resets = faults.jitter_buffer_resets - baseline_.jitter_buffer_resets;
    summary_->worst_ticker_delay_ms = faults_.WorstTickerDelayMs();
  }

  AudioFaultCounter faults_;
  AudioFaultCounter::Counts baseline_;
  Clock::time_point started_, next_sample_;
  std::set<std::string> legs_;
  std::optional<ConferenceAudioSummary> summary_;
  bool visible_ = false;
  bool running_ = false;
};

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_CONFERENCE_AUDIO_SUMMARY_H_
