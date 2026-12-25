# DoBooks 0.11.0 Preview

## One shelf across devices

Connect through **Online library** once. Paired books appear alongside local books on Bookshelf for phones and Reading desk for tablets and PCs. Search by title or author, filter by availability or reading progress, and sort by title or author. The highlighted book shows the saved place. Reading desk adds a passage preview for local books.

**Stream** opens an online book. **Download** keeps a copy. A matching download and online edition share one card marked **Available offline**. After a network interruption, choose **Download** again to resume on supported servers. DoBooks verifies the complete package before installation.

## Pick up where you stopped

A foreground shelf checks for changes on startup, on return and every 45 seconds. Tap the connection status to check sooner. For larger libraries, DoBooks checks the current book and up to 24 titles in rotation. An online-only book can show its track and time before you open it. A server with progress sync enabled is required.

After offline reading, the shelf reconciles saved changes when it reconnects. A rewind counts as a change. If both devices moved independently, open the book and choose which position to keep. The player never jumps during an active session. Speed and appearance stay on each device.

## Prepare on Windows

Select **Library tools → Upload new preparations to …** to send future preparations to one paired server with uploads enabled. Automatic upload starts off. Importing a book or connecting a server does not upload your existing library.

## Install

- Windows users can extract the entire portable ZIP and run `DoBooks/audiosubs_reader.exe`. Keep the runtime files together.
- On Android, update the same variant in place. **DoBooks Preview** uses a separate app ID and library. Both APKs use a development signing key. Windows binaries are unsigned.
- Existing 0.10 personal servers support these client features without an upgrade. The package format and profile locations are unchanged. Legacy hosts without a manifest digest cannot automatically link editions.
- See the [online library guide](https://github.com/lewdoherz/DoBooks/blob/v0.11.0/REMOTE_LIBRARY.md) for pairing, storage and recovery details.
