#include "media_controls.h"

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <systemmediatransportcontrolsinterop.h>

using namespace winrt::Windows::Media;

struct MediaControls::Session {
  SystemMediaTransportControls controls{nullptr};
  winrt::event_token token{};
  std::string title;
  std::string recording;
};

MediaControls::MediaControls() = default;
MediaControls::~MediaControls() { Clear(); }

void MediaControls::Clear() noexcept {
  auto old = std::move(session_);
  owner_ = 0;
  if (!old || !old->controls) return;
  try {
    if (old->token.value) old->controls.ButtonPressed(old->token);
    old->controls.PlaybackStatus(MediaPlaybackStatus::Closed);
    old->controls.IsEnabled(false);
    old->controls.DisplayUpdater().ClearAll();
    old->controls.DisplayUpdater().Update();
  } catch (...) {
    // The shell can already have released the session during shutdown.
  }
}

bool MediaControls::Update(HWND window, int owner, const std::string& title,
                           const std::string& recording, bool playing) noexcept {
  if (owner_ != owner) Clear();
  try {
    if (!session_) {
      owner_ = owner;
      session_ = std::make_unique<Session>();
      auto factory = winrt::get_activation_factory<SystemMediaTransportControls,
                                                    ISystemMediaTransportControlsInterop>();
      auto& control = session_->controls;
      winrt::check_hresult(factory->GetForWindow(
          window, winrt::guid_of<SystemMediaTransportControls>(), winrt::put_abi(control)));
      control.IsPlayEnabled(true);
      control.IsPauseEnabled(true);
      control.IsPreviousEnabled(true);
      control.IsNextEnabled(true);
      session_->token = control.ButtonPressed(
          [window, owner](const SystemMediaTransportControls&,
                          const SystemMediaTransportControlsButtonPressedEventArgs& event) {
            Button action;
            switch (event.Button()) {
              case SystemMediaTransportControlsButton::Play: action = kPlay; break;
              case SystemMediaTransportControlsButton::Pause: action = kPause; break;
              case SystemMediaTransportControlsButton::Previous: action = kBack; break;
              case SystemMediaTransportControlsButton::Next: action = kForward; break;
              default: return;
            }
            PostMessageW(window, kMessage, static_cast<WPARAM>(owner), action);
          });
      control.IsEnabled(true);
    }
    auto& control = session_->controls;
    if (title != session_->title || recording != session_->recording) {
      auto display = control.DisplayUpdater();
      display.Type(MediaPlaybackType::Music);
      display.MusicProperties().Title(winrt::to_hstring(title));
      display.MusicProperties().Artist(winrt::to_hstring(recording));
      display.Update();
      session_->title = title;
      session_->recording = recording;
    }
    control.PlaybackStatus(playing ? MediaPlaybackStatus::Playing
                                   : MediaPlaybackStatus::Paused);
    return true;
  } catch (...) {
    Clear();
    return false;
  }
}
