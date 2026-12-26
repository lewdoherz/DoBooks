# DoBooks 0.19.0 Preview

## Up Next and series playback

Open **Up Next** on the shelf to search your books, add titles and move them earlier or later. Starting a queued book takes it out of the queue. Browsing its details leaves it there.

When a recording ends at the end of the book, DoBooks offers the first eligible book in your queue. If the queue has no match, it looks for the next unfinished volume by series name and number. Use **Edit book details** to fill in missing numbers. Decimal numbers such as 1.5 work. DoBooks stops if the next volume is ambiguous, on hold, abandoned or has an unresolved reading status conflict.

Turn on **Autoplay next book** in **Up Next** to continue automatically with DoBooks in the foreground. Sleep timers take priority. Autoplay and **Download the next book** are separate, per-device choices and both start off. Automatic downloads start while the app is open and require Wi-Fi at the start on Android. Offline library remembers unfinished selections after a restart and shows the space used by installed books. Copies stay on the device until you remove them.

## Reading status and history

Tap the status on the shelf or in book details. Choose **Follow progress**, **Want to read**, **Currently reading**, **On hold**, **Finished** or **Abandoned**. Add a star rating or review finish dates. Marking a book finished leaves your audio position intact. For a reread, select **Currently reading** before finishing it again.

Paired devices share the queue, reading status, rating and finish dates for matching editions through a 0.19.0 library server with progress sync enabled. Offline changes are saved locally. When two edits disagree, choose which version to keep in **Reading status**. Upgrade the Ubuntu backup helper along with the server to include these records in encrypted backups.

## Bookshelf and Reading desk

Switch between a cover grid and a list on the phone. See what comes next without leaving the shelf. Wide desks put the queue beside the selected book and let you collapse the library column. Smaller tablets use a horizontal strip so the reading controls stay within reach.

## Install

Extract the entire Windows ZIP and open `DoBooks/audiosubs_reader.exe`. On Android update your existing variant. **DoBooks Preview** has its own app ID and library. Windows builds are unsigned and Android builds use a development key. Existing books need no conversion. Hybrid is unchanged.

[Reading guide](https://github.com/lewdoherz/DoBooks/blob/v0.19.0/README.md#up-next-and-reading-status) · [Server upgrade and backups](https://github.com/lewdoherz/DoBooks/blob/v0.19.0/deploy/ubuntu/README.md#up-next-and-reading-status)
