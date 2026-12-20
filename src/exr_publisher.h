#pragma once
#include <chrono>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <thread>
#include <utility>

// Single ordered consumer. Indices are contiguous so no per-frame task or
// allocation is needed. A slot remains owned until its packet has been sent.
class ExrPublisher {
  std::mutex mutex_;
  std::condition_variable changed_;
  int submitted_ = 0, completed_ = 0;
  bool stopping_ = false, failed_ = false;
  std::thread worker_;
public:
  double blockedMs = 0;
  unsigned stalls = 0;
  void start(std::function<bool(int)> publish) {
    worker_ = std::thread([this, send=std::move(publish)] {
      std::unique_lock<std::mutex> lock(mutex_);
      for (;;) {
        changed_.wait(lock,[&]{ return stopping_ || completed_ < submitted_; });
        if (completed_ == submitted_) return;
        const int index = completed_;
        lock.unlock();
        bool ok = false;
        try { ok = send(index); } catch (...) { ok = false; }
        lock.lock();
        if (ok) ++completed_;
        else failed_ = true;
        changed_.notify_all();
        if (!ok) return;
      }
    });
  }

  bool reserve(int slots) {
    std::unique_lock<std::mutex> lock(mutex_);
    if (submitted_-completed_ >= slots) {
      const auto start = std::chrono::steady_clock::now();
      changed_.wait(lock,[&]{ return failed_ || submitted_-completed_ < slots; });
      blockedMs += std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
      ++stalls;
    }
    return !failed_;
  }

  void submit() {
    std::lock_guard<std::mutex> lock(mutex_);
    ++submitted_;
    changed_.notify_one();
  }

  bool finish() {
    if (worker_.joinable()) {
      {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
        changed_.notify_one();
      }
      worker_.join();
    }
    return !failed_;
  }
  ~ExrPublisher() { finish(); }
};
