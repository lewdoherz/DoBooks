# DoBooks 0.27.0 Preview

## Bring your books online

Open **Library tools → Transfers** on Windows or Android. Choose a paired library, select installed books or **Select missing** and queue them together. The list distinguishes books already online, titles awaiting upload and editions that need review. Existing online copies stay intact.

From a cover grid, long-press a local cover to select multiple titles. On the Reading desk, use the checklist button or the Transfers shortcut. Updated book cards and cover badges show reading status and availability.

## Import and publish

Choose **Import and upload** in Imports to send a batch after local installation. **Import ready** continues to work locally.

Windows watched folders start in **This device only** mode, including folders set up in 0.26.0. Select a library under a specific folder to publish new, unambiguous imports automatically. Existing books and groups that need review stay local. Turn publishing off per folder. Use **Uploads** to cancel anything already queued.

## Resume interrupted transfers

The upload queue survives restarts, remembers its destination and works one title at a time while DoBooks is running. Pause or resume the queue and cancel individual pending uploads. Temporary connection failures retry up to four times. Check **Uploads** to retry a failed item. **Downloads & storage** opens the offline manager.

The 0.27.0 server retains confirmed chunks across service restarts for up to 24 hours from the last checkpoint. The sending device reserves the slot for 30 minutes. A new package can replace an incomplete transfer. Matching editions are skipped and conflicting editions remain separate. The 8 GiB upload limit still applies.

## Compatibility

Upgrade the library server for restart recovery. Older upload-enabled servers can still accept batches with their previous resume limits. Allow room on the device for one temporary package. The original source files are unnecessary after installation. Hybrid is unchanged.

Use the same Android variant for an in-place update. Standard and Preview have separate data. Android builds use the existing development signing key. Windows binaries are unsigned. Extract the complete ZIP and run `DoBooks/audiosubs_reader.exe`.

[Transfers guide](https://github.com/lewdoherz/DoBooks/blob/v0.27.0/README.md#transfers) · [Server guide](https://github.com/lewdoherz/DoBooks/blob/v0.27.0/REMOTE_LIBRARY.md#desktop-uploads) · [Checksums](https://github.com/lewdoherz/DoBooks/releases/download/v0.27.0/SHA256SUMS.txt)
