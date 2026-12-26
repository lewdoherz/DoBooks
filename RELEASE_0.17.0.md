# DoBooks 0.17.0 Preview

## Listening across devices

Paired devices now share daily listening totals for matching books, including time recorded since 0.16.0. Offline sessions catch up on reconnect. Retrying a sync keeps the same total. Local-only books stay on that device.

Tap **Today** on Bookshelf or Reading desk to see the combined totals. Use the plus button to set a daily goal, or the pencil to change or turn it off. The progress ring and seven-day chart show how you are doing. Each day follows the calendar of the device where you listened.

## Take your library offline

Open **Offline library**, select individual books, a collection, a series or all books, then review the download and installed sizes. Keep the page open during the transfer. Each package is verified before installation. Stop at any time and keep the completed copies. To continue later, select the group again. DoBooks skips books already on this device.

## Bookshelf and Reading desk

The shelf now shows today's listening time, goal progress and the number of books ready offline. Wider layouts add a seven-day overview and put search and grouping controls on one row.

## Upgrade

Extract the full Windows ZIP and open `DoBooks/audiosubs_reader.exe`. On Android, update your existing variant in place. **DoBooks Preview** uses a separate app ID and library. Windows builds are unsigned. Both APKs use a development signing key.

Cross-device listening requires a 0.17.0 personal server with `--sync-progress`. All devices paired to that library can see combined listening time for shared books and change the daily goal. If you have several libraries, the first saved library handles the goal. Update the backup helper alongside the server to include this history in encrypted snapshots. Older servers can still stream and download books. Goals and listening totals remain local with those servers.

Existing books need no conversion. Hybrid is unchanged.

[Listening and download guide](https://github.com/lewdoherz/DoBooks/blob/v0.17.0/README.md#daily-goals-and-listening-history)
