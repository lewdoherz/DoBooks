# DoBooks 0.18.0 Preview

## Keep listening while browsing

Open a book and press **Back** in the reader to put its controls at the bottom of Bookshelf or Reading desk. Tap the title or cover to return to the same page and audio session. Pause, play or close the book from the bar. Wider layouts include 15-second skips. The player stays available on book details and in Offline library. Choosing a different book saves and closes the first one.

## Pick up on another device

Pause on one paired device, then open the same edition on another. If the book is already open and paused, DoBooks checks for a newer saved position every 15 seconds in the foreground and when returning to the app. The receiving device stays paused until you press Play. A deliberate rewind transfers too. Playback speed stays local.

An active player keeps its position. If both devices have unsent changes, close and reopen the book to choose which position to keep. A 0.18.0 server with `--sync-progress` can show where the last position was saved using **PC**, **Tablet** or **Phone**. Older progress servers can still share positions without that label.

## Smart resume

After a pause of at least 30 seconds, Play can repeat up to 10 seconds from a nearby sentence. Where timing is unavailable, the fallback is five seconds within the current chapter and recording. Quick pauses, manual seeks and positions received from another device resume exactly. To turn this off, uncheck **More reader options → Smart resume**.

## Downloads and listening history

Leave **Offline library** to keep downloading while you read or browse. Keep the app running. A network interruption gets one automatic retry. You can stop and resume a selection, and completed books stay available. The listening panel compares the last seven days with the previous seven and estimates time left in the open book at your playback speed when durations are available.

## Install

Extract the full Windows ZIP and open `DoBooks/audiosubs_reader.exe`. On Android, update the variant you already use. **DoBooks Preview** has a separate app ID and library. Windows builds are unsigned and the APKs use a development signing key. No book conversion is required. Hybrid is unchanged.

[Playback and handoff guide](https://github.com/lewdoherz/DoBooks/blob/v0.18.0/README.md#mini-player-and-device-handoff)
