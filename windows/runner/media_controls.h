#pragma once

#include <windows.h>
#include <memory>
#include <string>

// OS callbacks can arrive on a worker thread. Dispatch only simple commands
// through the app window. The Flutter messenger stays on the platform thread.
class MediaControls {
 public:
  static constexpr UINT kMessage = WM_APP + 162;
  enum Button { kPlay, kPause, kBack, kForward };
  MediaControls();
  ~MediaControls();
  bool Update(HWND window, int owner, const std::string& title,
              const std::string& recording, bool playing) noexcept;
  void Clear() noexcept;
  int owner() const { return owner_; }
 private:
  struct Session;
  std::unique_ptr<Session> session_;
  int owner_ = 0;
};
