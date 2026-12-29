# DoBooks 0.37.0 Preview

## Stream books with less server storage

The server can play and seek through stored audio directly in a verified upload. It keeps a snapshot for books managed outside DoBooks and expands ZIP-compressed media as needed. Existing books, progress and pairing stay in place. On Linux, open **Online library → Refresh** to see free server space and the library cache size. Leave room for backups and the 2 GiB reserve.

Large synchronized books share a compact catalog budget. If that budget fills during verification, the completed upload stays available for retry under the usual resume rules.

## Prepare a book in the background on Windows

- In **Add books → Ebook + audiobook**, check the recording order and choose **Prepare in background**. Keep DoBooks open.
- In **Synchronization**, use **Pause now** during multi-track Precision transcription with a local model. **Resume queue** rechecks the source files, reuses completed tracks and restarts the unfinished recording.
- After at least 45 seconds of transcription, look for the estimated time remaining. Alignment and packaging take additional time.

## Return to your place

The Bookshelf and Reading desk separate activity and offline availability. The Reading desk labels the last seven days and distinguishes your saved reading place from the passage you last heard. The featured excerpt follows your reading mode when the text is on this device.

## Upgrade

Extract the complete Windows ZIP into a new folder and launch `DoBooks/audiosubs_reader.exe`. Finish any active preparation before switching. Windows binaries are unsigned. Precision models download separately.

On Android, update the variant already installed. Standard and Preview use separate storage and development signing keys.

For storage savings, upgrade the [library server](https://github.com/lewdoherz/DoBooks/blob/v0.37.0/deploy/ubuntu/README.md). Let it finish rebuilding the cache before reconnecting. Clients can still use earlier servers. Hybrid remains deferred.

[Checksums](https://github.com/lewdoherz/DoBooks/releases/download/v0.37.0/SHA256SUMS.txt)
