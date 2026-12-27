# DoBooks 0.25.0 Preview

## Add books

Select **Add books** on the Windows Reading desk or the **+** on Android. Choose a format to get started.

- **Ebook** opens a DRM-free, reflowable EPUB. Turn pages, search inside the book, save passages and sync your place without an audiobook.
- **Audiobook** opens MP3, M4B, M4A or WAV recordings. Select multiple files for a single book, review their order, then choose **Add audiobook**. The player opens in Now listening. Use the recording title to switch files.
- **Ebook + audiobook** opens the existing Windows preparation workflow for synchronized reading. You can also drop an EPUB and its recordings together on the Windows shelf.
- **Prepared book** imports a portable `.abook` on either platform.

You can drop a standalone book onto the Windows shelf too. The original files are left in place. The first import needs room for a temporary package and the installed book.

## A mixed library

Use **Filter and sort** to show only ebooks, audiobooks or paired books. On tablets and PCs, **Browse covers** opens a grid. Select a cover to feature that title on the desk. Phones gain a Recently added row on larger shelves. Format icons distinguish the three kinds of book. New illustrated jackets appear when a book has no cover.

## Online library

Upgrade the optional library server to 0.25.0. In **Details**, choose **Upload to** your paired, upload-enabled library for a standalone title. Reading positions, listening positions, notes and bookmarks sync through a server configured for progress sync.

On Windows, choosing **Upload new preparations** continues to apply to new paired books. Select **Include standalone imports** separately to upload new EPUB and audiobook imports automatically. Earlier readers see only paired titles on the new server.

## Compatibility

Use a 0.25.0 reader for standalone editions. Existing paired books and their saved positions still work. Preparing a synchronized pair creates a separate edition. It does not migrate standalone notes or progress. M4B playback uses the file timeline. Embedded chapter markers are not imported. EPUB rendering preserves book structure and common inline formatting, with no publisher CSS, fixed layout or DRM support. Hybrid is unchanged.

Install the matching Android variant or extract the entire Windows ZIP and run `DoBooks/audiosubs_reader.exe`. Windows binaries are unsigned. Android packages use the existing development signing key. Preview and standard Android installations have separate storage.

[Import guide](https://github.com/lewdoherz/DoBooks/blob/v0.25.0/README.md#add-books) · [Server guide](https://github.com/lewdoherz/DoBooks/blob/v0.25.0/REMOTE_LIBRARY.md#standalone-books-in-025) · [Checksums](https://github.com/lewdoherz/DoBooks/releases/download/v0.25.0/SHA256SUMS.txt)
