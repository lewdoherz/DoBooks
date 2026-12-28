# DoBooks 0.36.0 Preview

## Prepare long books on Windows

Precision can continue when overlapping speech clips produce word times that run backward. It keeps a longest sequence of ordered predictions and skips conflicting ones. Supplied timestamps still undergo strict validation. Progress stays on one line with a percentage and expandable recent activity.

For multi-file Precision books, retry with the same recordings and local model settings to reuse finished tracks. The current track starts again. Older builds did not save recovery data. Checkpoints are encrypted for the current Windows account, removed on success and cleaned up after seven days on the next eligible run. [Preparation recovery](https://github.com/lewdoherz/DoBooks/blob/v0.36.0/README.md#preparation-recovery)

## Find books faster

- Search and duplicate checks reuse title and author data. Large online shelves skip unnecessary reads for missing settings and positions.
- Linked copies stay grouped for duplicate review. If a separate copy also matches, the review includes every affected edition. No book is removed automatically.
- On phones, see several matches together on the Bookshelf. On tablets and PCs, compare matches beside the selected title on the Reading desk. Use **Ctrl+F** to focus the search field and **Escape** to clear it. **Search inside books** opens passage search.
- [Benchmark and verification instructions](https://github.com/lewdoherz/DoBooks/blob/v0.36.0/LIBRARY_PERFORMANCE.md)

## Upgrade

Extract the complete Windows ZIP to a new directory and launch `DoBooks/audiosubs_reader.exe`. The updated preparation worker is bundled. Keep any running preparation open until it finishes. Precision models download separately. Windows binaries are unsigned.

Update the Android variant already installed. Standard and Preview have separate storage and use the development signing key. A 0.35.0 library server needs no upgrade for these changes. Hybrid development remains deferred.

[Checksums](https://github.com/lewdoherz/DoBooks/releases/download/v0.36.0/SHA256SUMS.txt)
