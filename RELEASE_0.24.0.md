# DoBooks 0.24.0 Preview

## Faster Discover

The library server now builds compressed reading indexes. They contain ebook text, formatting, chapter references and word timings. Your device can search the text and find narration matches without downloading any audio. Open the library while connected to prepare indexes automatically. Search phrases stay on the device.

From the shelf, use **Ctrl+Shift+F** on Windows or tap **Discover**. After opening a match, return to Discover to resume your query and scroll position during this session.

## Read offline without downloading narration

- Choose **Details → Save ebook** or **Offline library → Read offline** for text and illustrations. Use **Read** when disconnected. Narration still streams when online.
- Enable **Keep all ebooks offline** in Offline library to include new titles automatically. Leave DoBooks open for automatic transfers. Android follows the automatic Wi-Fi setting.
- Select books with the checkboxes to download complete editions including audio.
- In **Storage and downloads**, choose a verified download and **Remove audio, keep ebook** to free space after syncing. Original imports, pinned full downloads, active books and unsynced changes stay protected.

Offline ebooks belong to the paired library. Removing a connection clears its text-only downloads and search data. Full downloads stay on the device.

## Notebook and library design

Select a result on a tablet or PC to read the surrounding text beside your results. Phones show a compact preview. Add or edit a note from the preview, pin a passage to the top, or star it for the Favorites filter. Book Details now opens that book’s Notebook. The wide Reading desk can show the selected book’s most recent or pinned note. Bookshelf has larger covers, more distinct playback controls and a shelf of favourite titles.

## Upgrade

Install the matching Android variant or extract the complete Windows ZIP and run DoBooks/audiosubs_reader.exe. The Android Preview has separate storage. Android packages use the existing development signing key and Windows binaries are unsigned.

Upgrade the optional server to 0.24.0 for compact indexes. Older servers continue serving the full manifest. Existing packages, pairings, reading positions and notes carry over. For consistent pin and favourite editing, update both readers. Hybrid is unchanged.

[Reading and storage guide](https://github.com/lewdoherz/DoBooks/blob/v0.24.0/README.md#offline-ebooks) · [Server guide](https://github.com/lewdoherz/DoBooks/blob/v0.24.0/REMOTE_LIBRARY.md#reading-indexes-and-offline-ebooks-in-024) · [Checksums](https://github.com/lewdoherz/DoBooks/releases/download/v0.24.0/SHA256SUMS.txt)
