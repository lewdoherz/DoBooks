# DoBooks

**DoBooks 0.37.0 Preview** lets you [pause long preparations](#preparation-queue-on-windows), see server space and stream stored audio from the original upload. The Bookshelf and Reading desk show the passage for the selected mode. See the [release notes](RELEASE_0.37.0.md), [library performance](LIBRARY_PERFORMANCE.md), [preparation recovery](#preparation-recovery) and [server storage guide](REMOTE_LIBRARY.md#server-storage). [DoBooks 0.8.0](https://github.com/lewdoherz/DoBooks/releases/tag/v0.8.0) is the stable release with shared reading positions, Bookshelf for phones and Reading desk for tablets and PCs. Open your existing books and resume listening without converting files. See the [upgrade guide](DOBOOKS_RENAME.md) for Windows storage and Android signing details.

The reader follows the original ebook text and preserves spelling, punctuation and inline formatting. Windows can generate word cues with **Precision** speech recognition, **Fast** acoustic matching or **Hybrid** gap filling. All three produce the same portable `.abook` format.

[Download DoBooks](https://github.com/lewdoherz/DoBooks/releases) or browse [earlier AudioSubs releases](https://github.com/lewdoherz/AudioSubsReader/releases). Local preview packages live in `dist/0.37.0/`. The portable Windows ZIP includes the small Fast matcher. Precision models download separately. Personal books are excluded. Android supports reading, listening and file imports.

Connect once through **Online library** with an invite from a [personal Ubuntu VPS](deploy/ubuntu/README.md). On phones, use Bookshelf. On tablets and PCs, select a book in Reading desk. The shelf checks the server when it opens, on return and every 45 seconds while active. Tap the connection status to refresh sooner. Windows hosting is available under **Library tools → Host on this PC**. See the [connection guide](REMOTE_LIBRARY.md) and [0.8.0 notes](RELEASE_0.8.0.md).

On Windows, use **Online library → Upload book** to send a prepared package. To send future preparations automatically, select your upload-enabled server under **Library tools → Upload new preparations**. This is off by default. The [Ubuntu guide](deploy/ubuntu/README.md) covers uploads, the optional nightly encrypted backup timer and recovery checks. An older server needs updating for uploads. Streaming and sync remain compatible.

Use [the alignment benchmark](BENCHMARK.md) to compare Fast and Precision, measure Hybrid recovery and score independent listening reviews. The benchmark works offline.

## Notebook and Discover

Open **Notebook** from the bottom bar on phones, the sidebar on wide desks, the bookmarks button on smaller desks, or **Library tools → Open Notebook**. On Windows use **Ctrl+N** from the shelf. To open **Discover**, use the search-in-books icon or **Ctrl+Shift+F**. Typing in the shelf search still filters book titles, authors and metadata. Submit a phrase or use the icon next to the field to search inside all books.

On tablets and PCs at least 760 logical pixels wide, tap a result to open a side-by-side preview. On phones the preview slides up. Edit a note in the preview or use **Passage actions**. Pins appear first. Star a passage to include it in **Favorites**. Both flags travel with synced passage edits and portable reading backups. Earlier readers may clear them when editing. Use **Details → Notebook** to browse one book. On a tall, wide Reading desk the selected book’s latest or pinned local entry appears above Up Next.

### Save a page or a recording

In **Read**, the bookmark button saves the current paragraph and character. This works in untimed chapters. At an illustration it uses the next text block when available. While listening, the button saves the recording and time. Use **Saved passages** to revisit either kind, or add a name, note or tags. On narrow screens find Saved passages and Appearance under **More reader options**. Existing audio bookmarks and highlights remain available.

The Notebook combines saved passages across editions. Filter by highlights, notes, ebook or audio bookmarks, book, author, colour, date or tag. Swipe the filter rows sideways on phones. Write a tag such as `#travel` in a note to group passages across books. Names and tags use the note field. Entries created before 0.23 have no known date and appear outside date filters. Removing a passage offers Undo. Restoring it creates a fresh entry, so old offline devices cannot undo the deletion themselves.

Long-press a row or use **Passage actions → Select for export** to pick entries. The export button saves selected entries, or the full filtered list when nothing is selected, to Markdown or plain text. Exports contain your notes and selected text. Keep them private.

### Search across books

**Discover** searches literal phrases across paragraphs, ignoring capitalization and differences in quotation marks. Results alternate between books. Choose **Show more** for the next group. Tap a result for the surrounding text without opening the book, starting playback or moving a saved position. **Read here** sets the ebook position. **Listen** previews a timed match or audio bookmark. **Return** restores the earlier audio position. Use **Keep here** on a timed text preview to adopt it. **Repeat passage** loops a timed selection. Save a highlight from the preview to replay it from Notebook later. A selection spanning multiple paragraphs saves a highlight for each paragraph.

After opening a match, reopen Discover during the same session to recover the query, selected book or author, result count and scroll offset. The last eight submitted or opened search phrases stay on this device. Clear them from the empty Discover search. Search terms are never sent to the library server. Imported and downloaded books work offline. Online editions need a first connection for text and timing data. A private 128 MiB cache on each device keeps recent reading indexes or legacy manifests by server and revision. The shelf prepares missing indexes after a successful refresh while the app is open. Cached passages remain searchable offline while available. Download a book to guarantee offline access to the reader and audio. Removing a server clears its search cache.

The Notebook refreshes saved passages when opened. A matching paired server with passage sync enabled shares edits. Reopen Notebook or the book when back online to retry. A 0.22 server already supports the required protocol. Update both readers to 0.23 for dedicated ebook bookmarks. Older readers may display them as short highlights and can change their type when editing.

### Portable activity history

**Back up reading data** now includes the daily listening, reading and pace counters recorded by this installation. Cached activity from other devices and Discover history are excluded. Restore merges counters using daily maxima on this installation, or restores them on a fresh replacement before pairing. Use this recovery path when retiring the old installation. For additional active devices, use normal sync. An installation with its own different activity identity skips the other journal and still restores the rest of the backup. Older backups remain readable.

## Book details and online suggestions

Select **Details** beside the reading button or below a book’s cover. On the reading desk, select a book in the left column first. The details page shows the available listening time, recordings, progress, location and organization. Use the pencil for manual edits. A book without artwork gets an illustrated jacket based on its title and author.

**Find online** runs a search on [Open Library](https://openlibrary.org/) using the displayed title and author. Select a different result or change either search field and try again. The publication year and edition count help distinguish results. Check the title and author you want to save. Tap a cover to select it, or use **More covers** to explore additional designs. Press **Apply selection** to save. You can keep an existing title or cover independently. Use **Edit book details** to reset the text or restore the original artwork.

**Automatic lookup** is off by default. Turn it on inside the details page to search whenever you open a book’s details on this device. Enabling it also searches the current book if the search panel is closed. The [Search API](https://openlibrary.org/dev/docs/api/search) receives the search title and author. Requests for works and [cover art](https://openlibrary.org/dev/docs/api/covers) use public record or image IDs and may load images from the Internet Archive. The app keeps a short-lived in-memory cache and stores selected artwork locally. It never sends book files, notes, listening positions or library credentials to the catalog provider. Accepted edits use normal book detail sync. The search inside Details only saves your selection when you apply it.

## Search the shelf

Use the search box or **Ctrl+F**. Words can match different fields, including the original title and author, edited names, narrator, series and collections. The count includes every matching edition. On a phone, multiple matches appear as a list. On the Reading desk, choose a match in the side panel. Clear the search with **Escape** or the × button to bring the activity and queue panels back.

**Search inside books** or **Ctrl+Shift+F** opens Discover for passage search. Searching the shelf itself only uses the local catalog.

## Possible duplicates

Open **Filter and sort → Possible duplicates** or use the review shortcut that appears on the unfiltered shelf when matches exist. Select **Details** to compare the source, available duration, narrator and reading status of related copies.

DoBooks flags reused IDs and matches on original or current title and author, ignoring case, punctuation and extra spaces. Two books without a listed author may match on title alone. Similarities are suggestions. Separate editions stay separate and the shelf never deletes or merges books based on their titles. A verified offline copy and its online entry already count as one card.

For a local import with an existing book ID, DoBooks compares the manifest and referenced recordings and illustrations. Matching contents reopen your existing copy with its progress. Different contents require a new ID. Your current edition stays in place.

## Organize your shelf

On a phone, use the pencil on a book. On a tablet or PC, select a book in **Reading desk** and use the pencil on the large card. The star toggles **Favorites**. Use **Filter and sort** for unread, in-progress or finished books. Search combines words from original and edited titles, authors, narrators, series and collections.

- **Collections** lets you create a named group, select several books or edit an existing group. A book can belong to more than one collection. Removing a collection leaves its books on the shelf.
- **Series** groups books by series name. Set an optional volume in **Edit book details**. Numbered volumes sort first in numeric order, including decimals like 1.5. Tap a series or collection on the featured book to open it.
- **Choose cover** imports an image from your device. **Use original cover** and **Reset text to original** work independently. Save changes to apply your edits.

These changes stay separate from the original book, audio, timing and reading position. Use **Library tools → Back up reading data** to include book details and custom covers in the portable JSON file. Keep this file private. A matching 0.14.0 library server with progress sync enabled shares edits with paired devices. See [library organization and sync](REMOTE_LIBRARY.md#book-details-and-collections).

## Browse your library

Select **Series**, **Authors** or **Narrators**. On a phone scroll the shortcuts under search sideways. On wide desks look in the left sidebar. Tap the author or narrator in book details to go directly to their page. Book titles open details and the play buttons open the reader.

A series page shows the proportion of finished books, numbers, offline copies and remaining recorded time when known. Check any gaps between whole volumes or repeated numbers in **Edit book details**. **Download series** selects eligible missing volumes in Offline library so you can review the size and confirm. **Show on shelf** filters the main library to that series.

Open **Collections → Smart collections** for eight live views. Continue reading, Want to read and Available offline use your current library state. Unfinished series shows remaining titles in series you have started. Highly rated collects four and five star books. Short listens uses a known duration up to four hours. Recently finished uses recorded finish dates from the last 30 days. Recently added uses the first time this device saw an edition, with the local manifest date as a starting point for local books.

Use the grid and list icons on the phone shelf. At supported widths the magnifying glass switches between large and compact covers. On larger desks drag the library divider to resize or double-click to reset. Use the sidebar button beside **Reading desk** to collapse the library.

## Add books

Choose **Add books** on Windows or the **+** button on Android. **Ebook** imports one DRM-free reflowable EPUB. **Audiobook** imports one or more MP3, M4B, M4A or WAV files. Review multi-file order before adding the audiobook. DoBooks uses the album, artist and track tags where available. New M4B and M4A imports use supported Nero and QuickTime chapters without splitting the recording. Tap its title in Now listening to choose a chapter. Unsupported or unusable chapter tables fall back to the file list. Existing packages keep their original chapter data.

You can also drop files onto the Windows library. A single EPUB opens as text. Drop several files or a folder to review them in Imports. To add a set of tracks as a single book directly, choose **Add books → Audiobook**. Original files stay in place. Allow free space for the temporary package, the installed book and any picker copies. Unsupported or damaged files can be rejected before import. DoBooks follows EPUB reading order, headings, emphasis, monospaced and struck-through text, common inline style declarations and supported raster illustrations. Appearance offers normal, open and wide letter spacing. External style sheets, fixed-layout reproduction and DRM removal are outside the importer.

Standalone ebooks open in Read. Audiobooks open in Now listening. Use **Filter and sort** to filter by format or **Browse covers** on the desk to select a book visually. Use **Details → Upload to …** for an installed title after refreshing a paired library with uploads enabled. On Windows choose **Include standalone imports** after selecting an automatic upload target to include new single-book imports. This option starts off. Bulk imports and watched folders have separate upload controls. Both default to local storage.

## Library review

Open **Library tools → Library review** or select the checklist beside **My library** on the Reading desk. Select a filter to narrow the list. Select the active filter again to clear it. Search accepts a title, author or narrator. Each count refers to individual editions. One book can appear in several categories.

- **Possible editions** compares titles and authors. It recognizes common labels such as Revised and Unabridged, and can suggest copies with different subtitles. Similar names are a reason to compare the books. Nothing is linked automatically.
- **Missing author** includes blank and unknown authors. **Missing cover** includes generated jackets. Open **Book details** to review online suggestions or make your own changes.
- **Check sync** flags conflicting details, status, audio saves or edition identities. Check the edition before resolving differences.
- **Linked** shows the individual members of groups available on this device, including members without outstanding issues.

The review runs locally. Choose **Edit metadata & covers** to start with the displayed editions selected.

## Metadata and covers

Open **Library tools → Metadata & covers**. On the Reading desk you can also select installed books in **Browse covers** and use **Edit selected covers**. Search by title, author or ID and choose **Select shown**. Selection carries across filters. **Clear all** starts over. On phones and smaller tablets the extra actions are under **Cover tools** (⋯).

- **Fill from linked editions** works locally. It checks the linked authors, series and volume numbers, and custom artwork. If the linked copies disagree on a field, that field is skipped. An edited blank author is preserved.
- **Find missing** checks linked editions first and then Open Library for a missing author or jacket. The catalog must return one exact title match after case and punctuation are normalized. A known author must match too. Ambiguous and truncated result sets are skipped. Use **Details → Find online** to choose among other results.
- **Match cover files** accepts multiple images. Use a book ID, title, **title – author** or **author – title** as the filename before the extension. If two editions have the same title, select one or use the ID. Multiple files aimed at one edition are skipped. Select one edition to **Choose one cover** with any filename.
- **Find replacement covers** asks Open Library for new artwork, even when a book already has a cover. **Restore original covers** clears custom artwork to show the embedded image or the illustrated jacket again.

Review the proposed changes. Deselect any items you want to skip, then choose **Apply**. **Undo last batch** is available while this page stays open. Changed or conflicting editions are skipped for review. Saved details use the existing library sync. Cover files are converted to bounded PNG thumbnails, and original files are left alone.

### Automatic lookup on import

Enable this separately in **Metadata & covers** under **Lookup & cover options** on narrow screens. It starts off on every device. New single imports, bulk imports and watched folders can fill missing authors and covers in the background. The same exact-match checks apply. Existing authors, custom covers and embedded illustrations are protected. Opening the shelf, reimporting an installed book or downloading a VPS title does not request enrichment. This preference is independent of **Automatic lookup** inside Details.

The online actions send titles and available author names to Open Library and request images by cover ID. Automatic work is best effort while DoBooks is running. After an interruption or network failure use **Find missing** to try again. Turn the setting off to stop queued lookups.

## Linked editions

1. Open **Details → Editions** on an installed book or a verified library title. **Library tools → Editions** starts with the featured book.
2. Choose **Link edition** beside another copy. Title and author matches appear first. Check the narrator and edition before linking. Use the search field to find different spellings or translations.
3. On the unfiltered shelf, linked editions occupy one place. Use the format shortcuts to open another edition or **Manage** to see them all. Searches, filters and upload selection list individual editions. **Unlink** removes just that edition from the group. It leaves files, metadata, notes, status, history, downloads and queue entries intact.
4. To reuse details, select **Use as source** and choose **Fill details** on a companion. Review the missing author, series with volume and custom cover. An existing custom cover and a manually edited author stay intact. The original package artwork remains available.

**Copy reading position** looks for the same paragraph, allowing for differences in whitespace and preceding material. Repeated text requires a unique match using a neighboring paragraph. **Copy listening position** checks track count, titles on multi-track recordings and durations within one second per track. Duration checks cannot identify a narrator or distinguish all cuts. Verify the recording before accepting. The preview shows the old and new positions. Copying updates only the selected position on the destination. Close an active mini-player for either edition first.

Linking keeps each format independent. The new [preparation workflow](#prepare-linked-books) can create a synchronized edition from two linked formats. [Library sync](REMOTE_LIBRARY.md#book-details-and-collections) shares links when both devices have matching editions.

## Preparation queue on Windows

- In **Add books → Ebook + audiobook**, expand a long recording list to check the order. Choose **Prepare in background** to send the pair to Synchronization. Keep the app open. **Create reading book** still lets you choose a destination for a portable copy.
- In Synchronization, **Pause now** stops an active multi-track Precision transcription using a local model and holds the queue. **Resume queue** checks the files again, reuses available checkpoints and restarts the unfinished recording. **Pause after current** lets the whole book finish first.
- After a sample of at least 45 seconds, an estimate shows the remaining transcription time. It excludes alignment and packaging. Restored tracks reset the estimate so that cache hits do not distort it.

## Synchronization workspace

On Windows, open **Add books → Synchronization** or **Library tools → Synchronization**. The Reading desk has a shortcut with the sound wave icon. Close any active mini-player before starting a listening review.

1. **Choose pairs** lists fully installed, linked standalone ebooks and audiobooks alongside possible pairs waiting for review in Imports. Multiple narrators or versions appear as separate choices. Search for the title or narrator, check the source names, and select the combinations you want. **Add files** lets you queue an EPUB and ordered recordings directly.
2. Choose settings once for the selection. Precision needs a local speech model. Fast works offline without a model download and requires at least 2 minutes 15 seconds of audio. Use **Add to queue**. To use different settings for different books, add another batch.
3. One book runs at a time. Keep DoBooks open. You can leave the workspace and read or listen. The shelf shows the current book and pending reviews. Open **Job details** for source paths, attempt number and recent worker messages.
4. **Pause after current** keeps the active job running. **Cancel** stops a single job. **Retry** restarts a failed or cancelled job. Multi-track Precision jobs can [reuse completed recordings](#preparation-recovery). Other books continue after a failure. After a restart, resume waiting jobs manually and retry interrupted ones. A queue entry checks the source sizes and modification times. If files changed, remove that job and select the sources again.
5. Open **Review alignment** and check the result. **Approve & import** verifies the package and installs it locally. A linked pair creates a new member of the existing group. A matching Imports entry is marked done. Original files, bookmarks and positions remain separate. A result without word timings cannot be approved.

The workspace keeps a private portable copy beside the local library until you remove the job. Allow room for that copy and the installed book. Use **Save a copy** on an imported job to export the package. Removing a job deletes its workspace copy only. To publish the approved edition, use **Transfers**. The workspace uses manual publishing even if automatic uploads are enabled for the original single-book workflow.

## Alignment review

Select **Review timing** under an installed Read & Listen book on the Bookshelf or Reading desk. On Windows you can also review pending jobs before import.

- The diagram shows word timing across the selected track. A flag marks a missing track alignment or a gap of at least 15 seconds, including leading and trailing gaps. Pauses, introductions, credits and music can explain them.
- Choose a recording and use the slider, **Start**, **Middle**, **End** or one of its longest gaps. **Listen to sample** plays up to 12 seconds with highlighted words and a short lead-in. It uses the source recording and leaves reading position, listening progress and activity history alone. Keep the source recordings available until review.
- Precision reports matched recognized words. Fast reports the fraction of audio mapped. Neither is a timing accuracy score. Sample different chapters and a few difficult passages before approving a book. If the editions differ or the timing drifts, check the recording order and language, then prepare again with appropriate settings.

## Timing corrections

Open **Correct timing** below an installed Read & Listen book on the Bookshelf or Reading desk. The shortcut starts near your listening position. You can also open **Review timing** and choose **Correct timing** at the current sample. On Windows, **Synchronization → Correct timing** lists installed editions. Approve a queued preparation first. Close the active reader or mini-player before editing.

1. Choose a chapter by title or number. Step through timed words with the arrows, use the slider or tap the timeline near a word. The upper lane shows the original and the lower lane shows your draft. Both use the same recording. **Listen & compare** plays up to 12 seconds, including a short lead-in. It leaves your saved positions and activity unchanged.
2. Choose word, paragraph or chapter. Set the step in milliseconds and tap **Earlier** if the highlight lags the voice, or **Later** if it leads. For one word, adjust either edge individually or move both together. Shifts that cross a recording boundary, reverse a word or increase an overlap are refused.
3. Check shifted, added and removed counts. Tap **Next change** to step between shifted or newly matched words. Counts describe differences, not timing accuracy. Undo and redo retain up to 30 steps in the current session. **Reset chapter** restores that chapter to the installed timings.
4. **Save copy → Save & link copy** installs another local edition. Keep room for the temporary portable package and the installed copy. Both editions have their own progress, bookmarks and notes. Group membership uses the existing details sync. Use Transfers to publish the new book. With both copies installed, open the corrected copy and turn on **Compare with parent edition** to compare it with the source.

Edits save automatically on this device under `timing-drafts`, keyed to the installed manifest. They survive a restart and clear when the corrected copy is installed. The original package and audio remain unchanged. Drafts do not travel through the VPS.

### Reprocess one chapter on Windows

Choose **Reprocess chapter**, review the recording intervals, pick a local speech model and language, and select **Run Precision**. You can download a model in the settings. Wait for any active batch preparation to finish first. Cancel to leave the existing draft alone.

The worker matches only the selected chapter's text. It uses the recordings spanned by its timed words, bounded by adjacent chapter cues or recording edges. It may decode the prefix of a long recording to locate the exact samples. Only the selected intervals reach recognition. A chapter with missing or interleaved anchors may require full preparation. A single-section book can use all of its recordings.

Compare the result with the current draft, then **Keep in draft** or **Discard result**. Keeping the result replaces timings in that chapter, including manual adjustments. Other chapters remain unchanged. Leaving the preview without keeping it discards that result.

## Prepare linked books

1. On Windows, install a standalone ebook and its matching standalone audiobook in full. Close the mini-player. Open **Editions** and link the pair. Resolve any outstanding details conflicts first.
2. Choose **Prepare Read & Listen**. If several installed ebooks or narrations qualify, pick the two sources. Check the track list and use matching, unabridged material. Choose your preparation mode and language and save the new portable `.abook` outside any watched folder.
3. Choose **Import and link** to put the new edition on the shelf. It inherits the ebook title, the available author, series and custom jacket, and the audiobook narrator. The installed text, inline formatting, illustrations, ordered track names and embedded audio chapters carry over. The output gets a new identity. If an automatic upload target is configured, the new linked edition follows that preference.

The originals keep their independent positions, notes and bookmarks. Use the position copy actions above if desired. To read on Android, upload the new edition or transfer its package. The original EPUB and audio file workflow is still available in **Add books**.

## Transfers

Open **Library tools → Transfers** on either platform, or choose **Transfers** in the Reading desk sidebar. Pick the paired destination from the library card. The card shows the catalog’s combined package size and the number of books installed here. **Downloads & storage** opens the existing offline manager, including storage usage, pins and removal of eligible offline downloads.

- **On device** lists installed books. Search by title or author. Select individual rows or **Select missing** for the current search. Check the named destination and press **Queue**. To start from a cover grid, long-press an installed book, select more covers and choose **Upload**. The desk also has a checklist button.
- **Uploads** shows pending and finished work. Pause and resume the queue, retry an individual failure or cancel a queued book. A book already in final verification can finish. Clearing history leaves the books in both places. A paused queue stays paused across restarts. Run DoBooks to continue transfers.
- **Imports** also offers **Import and upload** when a paired library accepts uploads. It sends the ready entries after local installation. **Import ready** still adds books locally. Groups awaiting review stay out of automatic publishing.
- On Windows, use **Imports → Watched folders → This device only** under a specific folder and choose its destination. Only new, unambiguous imports from that folder publish automatically. Choose **This device only** again to stop future publishing. Cancel already queued transfers separately in **Uploads**.

A queue entry is tied to its original library connection. Each upload checks the live catalog, skips a matching ID and manifest, and stops for review on a conflicting or unverified edition. Installed titles are exported one at a time using their original manifests and referenced assets. Allow space for one temporary package. Your source folder is no longer needed after installation.

Connection failures and busy servers retry automatically up to four times. Use **Retry now** after a longer outage. The 0.27.0 server saves confirmed chunks across restarts. See [upload recovery](REMOTE_LIBRARY.md#desktop-uploads) for retention and compatibility.

### Bulk import and watched folders

Use **Add books → Bulk import** or **Library tools → Imports**. Choose **Files** for a mixed selection. On Windows, **Folder** scans a tree once. The importer accepts EPUB, MP3, M4B, M4A, WAV and prepared `.abook` files. It skips dot-prefixed entries inside folders, symbolic links and unrelated extensions. Choose up to 10,000 supported files per scan and up to 5,000 recordings per audiobook.

1. Check the proposed books. Audio grouping uses folders, album and artist tags, CD or disc folders and chapter numbers. Ordering uses disc and track information with natural filename order as a fallback. Open the information icon for the source list.
2. Use **Split** to separate tracks. To make one book from separate recordings, **Select** at least two audio entries and choose **Combine**. Use **Track order** to adjust the sequence. Confirming **Import audiobook** starts that book.
3. For a possible pair, choose **Keep separate** to create two independent entries, or **Prepare pair** on Windows to open the alignment workflow. Pair preparation creates a new edition. It runs interactively and is separate from queue recovery.
4. Choose **Import ready** to start ready entries across the queue. Items marked for review wait for your decision. The queue works one book at a time. Pause after the current book, resume, cancel an item or retry a failure. **Clear finished** removes completed and cancelled entries from history. Installed books are kept.

Imports are device-local. Android copies selected documents into private staging, so allow space for both staging and installation. Leave Windows sources available until import finishes. After a restart the queue retries an interrupted book from the beginning and checks for an existing installation. A failed item does not block the rest. If files have changed, cancel the stale entry and select the updated source again.

On Windows, **Watch folder** opts a folder and its subfolders into automatic local import. DoBooks checks at startup and about every 15 seconds while running. Two matching scans at least 15 seconds apart are required before files enter the queue. For slow or interrupted copies, finish copying outside the watched folder and move the complete set in together. New tracks in a known group or changes to a known source require review. **Stop watching** stops future scans. It leaves queued items and installed books in place. Clearing history preserves the record of observed file paths, sizes and modification times so subsequent scans skip unchanged sources.

## Prepare a synchronized pair

Use the original sources. Preparation creates a separate edition with its own saved positions and notes.

1. **Windows:** choose **Add books → Ebook + audiobook**, a DRM-free EPUB, and its audiobook files. Files are naturally sorted when added; use **Move earlier** to correct their order.
2. Choose **Precision** (default), **Fast** or **Hybrid** (experimental). Fast works offline without a model download or a GPU. It uses the EPUB language for `auto` and accepts an explicit narration language. For Precision in English leave **small.en + English word timing** selected and the language on `auto`. If the models are missing, use **Download selected model** once. The app selects **CUDA** and **float16** on detected compatible NVIDIA systems with the required runtime, otherwise **CPU** and **int8**. For other languages use a multilingual model.
3. Press **Create reading book** and choose an output folder. Preparation writes a new `.abook` file, with a numbered name if necessary; original inputs and existing packages are not overwritten.
4. Press **Import and read**. The package contains the ebook text, illustrations, encoded audio and timing. Source files are left intact. Copy the package to another computer or Android device for playback.
5. **Android** can open the result from the online library or through **Add books → Prepared book**. Standalone files can also be imported directly on Android. Alignment runs on Windows.

## Preparation recovery

In Windows Preview 0.36.0, Precision skips conflicting speech model timings instead of failing an entire recording when two clips overlap. DoBooks keeps the words in their original order. Validation of supplied transcripts remains strict. Progress updates in place, and **Recent activity** shows the last few changes.

For multiple audio files and a local Precision model, retry with the same audio, model, language, device and compute settings. DoBooks verifies the content of each completed recording and the model files. It restores matching tracks and restarts an unfinished track from its beginning. The EPUB alignment runs again. A single long recording, a chapter correction and a supplied transcript do not use checkpoints. Work from older versions cannot be recovered.

The temporary word data is encrypted for your Windows account in `%LOCALAPPDATA%\DoBooks\Preparation`. Successful packaging removes the checkpoints it used. The next eligible job cleans up files more than seven days old. You can delete these temporary files between jobs to start over. No recovery data goes into the online library.

## Reading modes and pages

Choose a mode from the featured book on **Bookshelf** or **Reading desk**. Inside a book, use **Reading mode** beside the title to change mode and layout. DoBooks remembers the last mode you used for each book on this device. Select the featured book or use its main button to resume that mode. The adjacent icons switch modes.

- **Read** pauses narration. Turn pages, scroll, search the text or pick a chapter without seeking the audio. When there is no saved text position, reading starts at the aligned word if one is available, otherwise at the beginning. Subsequent visits return to the saved text. Use **Listen from here** to start at the next available timing in the chapter.
- **Read & Listen** follows the spoken words. Turning a page by hand or dragging the text pauses following. **Resume following** returns to the narration. Browsing here leaves the separate Read position alone. Open **Reading mode → Read** and choose **Read from narration** at an aligned word, or **Read from this page** while browsing, to set a new reading position.
- **Listen** opens the cover and audio controls. The down arrow returns to the synchronized text. Existing playback, handoff and sleep settings still apply.

In **Aa**, choose **Phrase** or **Sentence** to keep a passage highlighted during pauses between its words. A comma ends a phrase but can stay inside a sentence. The highlight clears between separate passages, paragraphs and tracks. **Word** keeps the original start and end time of each spoken word. These display settings work with existing books and require no reprocessing.

Choose **Scroll**, **Pages** or **Two pages** separately for Read and Read & Listen. The last option shows a spread when the reading area is at least 720 logical pixels wide. Hide the sidebar for more room. Adjust margins, paragraph spacing and justification in **Reading mode**, and font, line spacing and palette in **Aa**.

Swipe horizontally, tap an outer edge, or use the page buttons. On Windows, use Page Up, Page Down or the arrow keys. Space turns a page in paginated Read mode. Shift + Space goes back. Page numbers count from the start of the current chapter and adapt to type size and screen width. DoBooks saves a paragraph and character offset so that another device can display the correct passage even if page numbers differ. The remaining reading time starts at 1,200 text characters per minute and adapts to your measured reading pace.

The book and headphones icons distinguish text and audio progress on the shelf. Text progress is the saved location in the book, independent of finish dates or listening statistics. A [0.21.0 server with progress sync](REMOTE_LIBRARY.md#ebook-positions-in-021) shares it across paired devices. Without that server it stays local. A portable reading backup includes the saved text position.

### Audio navigation

Playback includes play/pause, seeking, speed, track selection, chapter navigation, automatic track advancement and resume across paired devices. **Word**, **Phrase**, **Sentence** and **Dual** set the spoken highlight range. Phrase and sentence boundaries expand around a timed word.

Following keeps the active word visible, including inside paragraphs longer than the screen. Manual scrolling pauses following without changing the audio position. Tap **Resume following** to return to the narration. Unaligned intervals clear the highlight. **Alignment details** reports matched recognized words and preparation warnings.

Tap the chapter name above the slider to search by title or number. Larger screens have a collapsible sidebar for chapters and books. A timed chapter jumps to its first matched word. Opening an untimed chapter lets you read without moving the audio. Tap the book title for audio files. The player includes previous and next chapter, 15-second skips and playback from 0.5× to 3×. In the scrolling player on Windows use Space to play or pause and Left and Right to skip. Ctrl plus either arrow changes chapters.

Select text by long press on Android or select and right-click on Windows. **Listen from here** starts at the first matched word in the selection. **Highlight** saves the selection. **Add note** attaches a note. Open **Saved passages** with the bookmark button or **More reader options** to save the current audio position, jump back, edit a note or remove an entry. A 0.12 server with progress sync enabled shares saved passages between devices paired to that library. Older servers keep them on this device. **Previous sentence** and **Next sentence** remain available in **More reader options**.

### Listen in the background

Open **More reader options → Now listening** or tap the headphones on larger screens. Tap the chapter name to move through the book. Use the down arrow to return to the text at the current position.

- **Android** — Start playback and use Home or lock the screen. The media session shows the book and recording, with cover art when available. Play, pause and skip 15 seconds using the system controls. The controls shown depend on your device and lock-screen settings. Media keys for next and previous skip across recordings when the book timeline is known. Tapping the notification returns to the reader.
- **Windows** — Minimize the window to keep listening. System media controls support play, pause and 15-second skips. Next and previous in the reader still move by chapter.
- Keep the book open. Closing the reader, dismissing the Android task or exiting the app ends the session. Streaming requires a connection to your library.

**Sleep timer** offers presets from 5 to 90 minutes, a custom duration from 1 to 180 minutes, **+5 min** and **Cancel timer**. Minute timers keep counting during a pause. Choose **End of this chapter** for a timed chapter or **End of this recording** for a known audio duration. Jumping beyond a selected boundary clears it.

Open **Listening statistics** from **Library tools**, **More reader options** or the chart in **Now listening**. See today, the past seven days, your streak, all-time totals and time by book. Replaying a passage counts again. A minute of playback at double speed counts as one minute. Pauses, buffering and skipped audio add no time.

### Up Next and reading status

Open **Up Next** from Bookshelf or Reading desk to find books by title, author or series. Use the arrows to change the listening order. You can also add or remove a book from its details. Starting playback takes it out of Up Next. The shelf shows upcoming covers in a strip or in a side panel on wide desks.

At the end of the last recording, DoBooks offers the first eligible queued title. Without one, it looks for the next unfinished volume in the same series. Set the series name and number under **Edit book details**. Decimal numbers work. If two editions have the same next number, choose one yourself. On hold and abandoned books stay out of automatic playback. Enable **Autoplay next book** to continue in the foreground without pressing **Open**. Sleep timers take priority.

Tap a book's status to choose **Follow progress**, **Want to read**, **Currently reading**, **On hold**, **Finished** or **Abandoned**. You can also rate the book from one to five stars and see finish dates. Changing status preserves your position. Mark a book **Currently reading** for a reread to record another finish. Matching editions share these changes and queue order on a 0.19.0 server with progress sync. If edits conflict, open the status and choose which version to keep.

**Download the next book** in **Up Next** and **Keep Up Next offline** under Storage control the same option. Automatic downloads and autoplay start off. Set them separately on each device.

### Mini-player and device handoff

Press **Back** from the reader to keep the book open while browsing. Leave full screen, focus mode or a temporary search preview first. The bar shows the active chapter and playback clock. Tap its cover or title to return, or use **×** to save and close. You can also use **More reader options → Close book**. Switching books closes the previous session. Close the player before changing server connections or restoring a backup.

Pause on your PC, tablet or phone and wait for the position to sync. Open the same edition on a paired device, or leave it open and paused. The foreground reader checks every 15 seconds and when you return. It also checks before Play if the last check was more than three seconds ago. The newest server version wins even after a rewind. A new position arrives paused and keeps your local speed. Playing, previewing, looping and unsaved edits prevent automatic jumps. If both positions changed independently, reopen the book to choose.

**Smart resume** is on by default. After 30 seconds away, Play repeats a nearby sentence starting up to 10 seconds back or replays up to five seconds of context within the current chapter and recording. Manual seeks and handoffs clear the local pause time. Toggle it in **More reader options**.

## Reading activity and handoff

Tap the goal or activity ring on the shelf, or open **Library tools → Activity**. Choose **Combined**, **Reading** or **Listening**. Use the plus or pencil button to set the daily minutes for that view, and tap a square on the activity calendar to inspect a date. The dashboard shows the past seven days, the current month and year, streaks, completion dates and all-time totals by book.

- **Reading** counts time with the ebook visible in Read mode and time spent following the recording in the foreground. Leaving the app or opening another view pauses quiet reading. After two minutes without interaction the timer waits for another tap, scroll or page turn. This is an estimate of active time.
- **Listening** keeps the existing playback clock, including time spent listening in the background.
- **Combined** adds quiet reading to listening. A minute following the recording counts once here and also counts toward both individual goals. Concurrent sessions on separate devices each contribute time.

Open **Reading session** in the bottom bar of Read mode. The chapter and book estimates learn from ordinary forward page turns that take 5–120 seconds at a plausible pace. After at least 60 words and 30 seconds of samples, DoBooks uses the measured words per minute for this book or your library average. Words are estimated from space-separated text. Scroll mode uses your learned pace but does not train it. A daily reading goal also gives an estimated finish date at that pace. Enable **End-of-session summary** in Activity for a recap after at least a minute in Read mode.

Use **Finish book** in the session panel or the checkmark at the end of the last page. Add an optional rating and save the completion date. If another book is ready in Up Next or the series, you can open it immediately. Both saved positions stay intact.

While Read is open on a paired device, DoBooks checks for a new ebook location every 15 seconds and on return to the foreground. **Continue** takes the new place. **Keep this place** keeps and syncs the current page. The prompt does not seek the recording. Independently changed positions still use **Review changes** on the shelf.

**Recently active** shows up to eight other unfinished books you recently opened on this device. The right panel on wide Reading desks combines weekly activity with Up Next. Use the panel button in the shelf header to hide or show it. **Aa → Page → Cover colours on the shelf** optionally tints the featured book using its artwork.

A [0.22.0 library server](REMOTE_LIBRARY.md#reading-activity-in-022) shares reading totals, reading pace samples, goals and ebook handoff labels for matching books. Older servers keep the features they already support. Recent books, preferred modes and session summary settings stay on the device.

### Daily goals and listening history

Tap the headphones in **Activity** or choose **Library tools → Listening statistics**. In **Listening statistics**, use the plus or pencil button to choose a preset, enter a custom target of 1–1440 minutes or turn it off. The ring shows today's progress. The seven-day view counts days that met the current target. Your streak counts consecutive days with listening activity, including a streak through yesterday if you have yet to listen today.

DoBooks keeps the original 0.16.0 journal. With a 0.17.0 personal server running `--sync-progress`, each paired device automatically shares its daily totals for matched editions and its goal. This includes earlier recorded time for those book IDs. Books unique to this device stay local. If you pair several servers, the first saved library handles the goal. Each device groups listening by its own calendar date. Two devices playing at the same time each contribute listening time.

Offline changes stay on this device until the library reconnects. Open the shelf or tap its connection status to refresh. If a goal was changed on another device while you were offline, DoBooks shows the newer server goal and lets you edit it again. Older servers still support local goals and history.

## Offline ebooks

| Availability | Reading | Listening |
|---|---|---|
| Online | Open while connected | Stream |
| Ebook offline | Text, chapters, bookmarks and illustrations work offline | Stream when connected |
| Complete download | Read offline | Listen offline |

Choose **Details → Save ebook** or **Offline library → Read offline**. When disconnected, choose **Read**. Use **Remove ebook** to release the text-only copy. Downloads keep your progress and saved passages. Use **Keep all ebooks offline** to include new titles while DoBooks is open. Automatic transfers follow the device Wi-Fi preference. Turning off this setting leaves completed downloads in place. Offline library checkboxes still download complete packages. The full-book storage limit applies to full downloads. Ebook storage and the search cache are shown separately.

In **Offline library → Storage**, use the remove button next to a verified full download and choose **Remove audio, keep ebook**. DoBooks creates the ebook from the local copy before releasing the full download. A saved ebook remains readable when you clear the temporary search cache. Removing the server connection also removes its ebook-only copies. Full downloads and reading data are retained.

### Download an offline library

Open **Offline library** on the shelf or in **Library tools**. Pick individual books or choose a collection or series and **Select all**. To download the whole library, select all under **All books**. Selections carry over between groups. Review the total size and press **Download**. Choose **Keep downloading on shelf** to browse or read. Downloads continue while DoBooks is running. A network failure gets one automatic retry.

The queue checks space, verifies each package and installs the book before moving on. Installed books and ambiguous editions are skipped. **Stop downloads** leaves completed books in place. If interrupted, retry the remaining selection. After a restart, reopen Offline library to review and resume the remaining selection. It also shows the disk space used by your installed copies. By default finishing a book keeps its download. Go to **Filter and sort → On device** to read without a connection. The audio, ebook and illustrations are saved together.

### Offline settings for each device

Pin a title with **Keep offline** in book details or the pin icon in Offline library. Choose any series, collection or **All books** and select **Keep series offline**, **Keep collection offline** or **Keep library offline** to include future additions. Group pins follow the group name across your paired libraries on this device. If you rename a group, update its pin. Individual pins follow the selected server edition. Unpinning keeps installed books.

Under **Offline library → Storage**, set **Books ahead** to one, two or three. Turn on **Keep Up Next offline** to fill those slots from the queue, then from the last title's numbered series. An installed title counts as one slot. Pinned groups download independently. Keep DoBooks in the foreground. On Android **Start only on Wi-Fi** is on by default and checks the network at the start of each automatic transfer and retry. It does not interrupt a running transfer if the network changes. Manual downloads and Windows use the current connection.

**Installed book limit** includes imported books when deciding whether another download fits. The app checks free space separately for downloading and unpacking. Reducing the limit keeps existing books. Storage lists installed books by size. Verified downloads can be removed individually when unpinned, closed and synchronized.

**Remove finished downloads** defaults to Never. Choose a delay from one to 30 days to release verified copies after a successful shelf sync. DoBooks checks each download against its installation receipt. It excludes original imports, older downloads without a receipt, altered folders, pinned and queued titles, active playback and editions with unresolved reading changes. The online copy and personal reading data stay in place. The offline rules work with the 0.19.0 server.

### Find and revisit a passage

Choose **Find** in the sidebar, the phone search icon or **Ctrl+F** on Windows. Search works inside the open book. It matches case-insensitive literal phrases, including across formatting runs and paragraphs. Straight and curly quotes match. Search terms stay on the device. A downloaded book works offline.

Tap a result to preview the text and pause at its first timed word, or use the result’s play button to listen. Untimed matches open as text. The search underline is separate from the narration highlight. Choose **Return** to restore the original position and playback state. After a timed preview, **Keep here** saves the current audio position. Until then, the original place remains the resume point, including on paired devices. If you already made a normal navigation jump, use **More reader options → Return to previous position** or **Alt+Left** during the same session.

In a timed preview, the repeat button loops between matched cues. You can also select text and choose **Repeat selection**. Use **Saved passages** to filter by type or search chapter names, notes and highlighted text. Highlights have four colors. Open the passage menu to change a color. Use **More reader options → Focus mode** for minimal playback controls and search.

On Android, Media3 keeps playback running when you leave the app or turn off the screen. Use system media controls to pause and resume. Closing the book with **×** or dismissing the app from Recents ends the session. Reopening a book restores progress in a paused state.

### Hybrid preparation

Select **Hybrid** on Windows or set `"engine": "hybrid"` in a Precision request. DoBooks keeps every Precision timing and uses Fast to look for short, complete runs of one to four missing words. Both engines must agree on nearby words within the same track and paragraph. A poor match or an unavailable Fast runtime leaves the Precision result intact and adds a warning. The second pass takes extra time.

Open **Alignment details** to see how many timings were estimated separately from recognized words. Compare the **(Hybrid)** copy before making it your preferred book. It has its own ID and progress. Existing books are left intact. See the [preview notes](RELEASE_0.9.0.md).

### Fast preparation

Use Fast for a matching, unabridged ebook and recording. This Windows worker runs the full Libri matching pass before writing a portable package. It analyzes speech patterns in a stream of overlapping audio windows and maps reliable intervals to the original text. A book needs at least 135 seconds of audio and sufficient Latin or Cyrillic text. Short inputs, different editions and abridgements may fail. English, Spanish and Romanian have dedicated spelling rules. Other supported scripts use general rules.

**Alignment details** reports the share of audio mapped by Fast. Precision displays matched recognition words. These percentages measure different things. Neither measures word timing accuracy. Try Precision if highlights jump in dialogue or around pauses. Fast writes a separate file with a **(Fast)** suffix and a new book ID. Both versions can stay in the library.

For the CLI, set `"engine": "fast"` in the request below and omit the model, device and compute type. Precision and Hybrid accept supplied transcripts. Precision is the default when `engine` is omitted.

The [Fast implementation notes](worker/fast/README.md) describe build tools, upstream sources and verification.

## Corrected edition upgrades

Choose **Correct timing → Save copy** to create a new edition. If the original is connected to a writable library with edition support, select **Upload to** to queue the entire corrected book. The checkbox starts off. You can also publish later from Transfers. No raw draft or private notes are embedded in the package.

Refresh your shelf, install both copies and open **Linked editions → Manage**. Select the original or its direct correction as the source, then choose **Review upgrade** on its companion. The review verifies the parent manifest and checks that both copies have identical text blocks, tracks and audio bytes. For different recordings or translations, the individual position tools remain available.

Choose which missing positions and Notebook entries to copy. An existing reading or listening place stays in place. Passages keep their notes, ink and bookmark flags. DoBooks skips previously copied and deleted entries. Close the mini-player for either edition and resolve any sync conflicts before starting. If an operation stops midway, review again to copy the remaining items. The two editions continue to track their own progress, notes and listening history.

Choose **Make default** to feature one linked edition on this device. You can still select any other copy. **Clear default** returns to recent-edition selection. Your choice is tied to the installed or online manifest and does not transfer to another device.

## Reading themes

Choose **Aa → Themes** from the library or reader. Start with Paper, Dusk, Midnight or Large print, or enter your own page and accent colors. DoBooks adjusts text for contrast. Choosing a palette under **Page** clears custom colors. Adjust text weight, size and spacing there and select a highlight under **Highlight**. **Save current theme** keeps these settings together. You can name up to 20 themes and rename, update or remove each from its menu.

To share the active style and saved themes, refresh the online library and select **Sync with** in Themes on each device. Pick one library running the 0.34.0 server or later with progress sync enabled. Changes are saved locally first. Styles sync after edits and when the library reconnects. If two sets differ on first connection or after competing edits, open **Aa → Themes** and choose which set to keep. This replaces the other set, including its saved themes. You can disable sync on a device and keep its current settings.

Audio timing, page turns, reading modes, playback, download rules and library layout stay on this device. Personal reading backups include styles, excluding the sync connection and calibration.

## Follow the narration

Choose **Read & Listen** on a paired book. Its button stays visible on the Bookshelf and Reading desk alongside **Read only** and **Listen**. The filled action resumes the preferred mode. The information icon beside availability opens book details.

In **Aa → Highlight**, choose **Dual** for a soft sentence background with an underline on the current word. Play the silent sample to see the effect. Existing settings carry over until changed. The underline clears in pauses while the sentence stays lit. **Hold between passages** extends the background across breaks between sentences or phrases in one paragraph and recording. It stops at a paragraph or track boundary. **Focus on narration** softens nearby paragraphs while following. Manual browsing and search restore full contrast.

The sentence controls and highlighting share punctuation rules for common English titles, initials, numeric separators, dialogue and ellipses. Ambiguous abbreviations and unusual punctuation can still split or join sentences incorrectly. In scroll view, choose **Upper**, **Middle** or **Lower** as the follow position. **Gentle** and **Quick** adjust scroll and focus transitions. **Off** or the system reduced-motion setting makes automatic moves immediate. Page layout can move up to two lines to keep a sentence beginning on a fresh line together.

### Calibrate this device

If the words light up before you hear them, open **More reader options → Highlight timing** and move the slider toward **Later**. If the voice gets ahead of the text, choose **Earlier**. The same controls are under **Aa → Highlight**. Opening calibration in the reader pauses narration. Replay a sample of up to 12 seconds at normal speed with the usual audio output. The sample has a separate player and leaves your position alone. Press **Apply** to save and then resume the book.

- Adjust in 25 ms steps. The fine range extends to 150 ms in each direction. Use the extended range for up to one second. **Reset** returns to zero.
- **Only this book** sets an override for this edition on this device. Turn it off and apply to use the device default again. The library's **Aa** panel adjusts the device default without playing a sample.
- The adjustment accounts for playback speed and only moves the visible highlight and following position. It stays out of library backups and cross-device progress. To change the actual word timings in an edition, use [Correct timing](#timing-corrections).

## Appearance and playback time

Tap **Aa** in the library or reader. The **Page** tab controls the theme, typography and audio timeline. The **Highlight** tab previews the highlight range, style and color. Changes apply immediately and are saved on this device.

- Choose **Parchment** (formerly Classic), **Sepia**, **Ocean**, **Midnight**, **Monochrome** or **OLED**. Midnight and OLED select Dark mode. You can still switch to **System**, **Light** or **Dark**.
- System font, PT Serif, PT Sans, or IBM Plex Mono, with a **14–40** font-size range and compact, regular or relaxed line spacing. New installations start with PT Serif and a honey-colored word highlight. Existing saved fonts and colors are preserved.
- **Reading width:** **Standard** keeps the existing centered column and margins, **Wide** expands the column, and **Full width** uses the available window width with small edge padding. This applies in both windowed and fullscreen reading; narrow screens retain their existing padding.
- **Highlight style:** Background, Underline, Text color, or No color. Color styles offer presets or a custom `#RRGGBB` color, with contrast adjustment where necessary. Dark mode shades the chosen background color to keep the spoken words white. Switching back to light mode restores the original highlight color.
- **Bold spoken text:** an independent switch that combines with any color style. Choose No color for bold alone, or disable bold while retaining the chosen color. Ebook italics, underlining and heavier weights are preserved. Existing bold-only settings automatically become No color with bold enabled.
- Word, phrase, sentence or dual highlighting.
- Whole-book, current-chapter or current-file timeline.

**Whole book** is the default timeline. Tap the center label below the slider to change it. The marks on the book timeline show timed chapters. Drag to preview the target and release to seek. Whole-book seeking crosses file boundaries and preserves speed and play/pause state.

The slider shows recorded time. The chapter header estimates listening time left at the current speed. If the book duration or chapter boundaries are unavailable, the slider can use file time.

## Page turns

In **Reading mode**, select **Pages** or **Two pages** and expand **Page turns**. The standard tap zones occupy 18% of each side. Wide zones occupy 30%. Reverse the tap directions for one-handed reading or turn taps off entirely. Horizontal swipes are independent. Page arrows and keyboard shortcuts retain their usual direction.

Select **Apply** to save the controls on the device. Turn pages at the edges during fullscreen reading and tap the center to reveal the controls. **Keep fullscreen controls visible** prevents automatic hiding. Accessibility navigation takes precedence and keeps the controls available.

## Fullscreen reading

Tap the fullscreen icon in the player or open **More reader options** (`⋮`) → **Fullscreen**. The book fills the display with navigation, track details and playback controls hidden. Audio, highlighting and following continue normally.

- Click or tap the page to reveal controls temporarily. They hide again after about four seconds; revealing them does not resize or reposition the book viewport.
- Menus, dialogs, active control gestures, keyboard focus and text selection keep revealed controls available while you use them. Accessible-navigation mode keeps controls visible instead of hiding essential actions.
- **Windows:** **F11** toggles fullscreen and **Escape** exits it. The native window fills its current monitor without a title bar and restores its previous normal or maximized presentation on exit.
- **Android:** **Back** first leaves fullscreen without closing the book. Swipe from a screen edge to reveal Android's system bars temporarily.

Fullscreen is a reader-session mode, not a saved appearance setting. After leaving it, ordinary Back closes the reader and saves progress as before. Manual scrolling and paused playback remain unchanged when entering, revealing controls, or leaving fullscreen.

## Build and run

Use a Flutter SDK compatible with `pubspec.yaml`. Building Windows requires the Visual Studio C++ desktop tools, JDK 21 and Python 3.12 x64. The notice collector checks for CPython **3.12.10** and its matching Windows dependencies. The LGPL FFmpeg/PyAV builder downloads checksum-pinned inputs into the project build cache. Android builds require an Android SDK and JDK.

```powershell
flutter pub get
powershell -ExecutionPolicy Bypass -File scripts/build_windows.ps1
flutter run -d windows --target lib/main_windows.dart
```

The setup script creates this project's own `worker/.venv`. To choose a Python installation:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/setup_worker.ps1 -Python C:\path\to\python.exe
```

Package the standalone Windows preparation worker and build the application:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/build_windows.ps1
```

Run `build/windows/x64/runner/Release/audiosubs_reader.exe`. Keep the **entire Release directory**, including `preparation_runtime`, DLLs and Flutter data. A packaged build does not require installed Python or the old app. Models are downloaded separately. Use `-SkipWorker` only when the packaged worker is already current. The first Windows launch presents the bundled third-party component terms; acknowledgement is stored locally and requested again if those terms change.

Build the player-only Android APK:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/build_android.ps1
```

The script saves `dist/0.37.0/DoBooks-0.37.0-android-arm64-x86_64.apk`. The local configuration uses a development signing key. In-place Android updates require the original signing key and the same application ID.

Use `powershell -ExecutionPolicy Bypass -File scripts/build_android.ps1 -Preview` to build `dist/0.37.0/DoBooks-Preview-0.37.0-android-arm64-x86_64.apk`. **DoBooks Preview** has its own library, preferences and progress. Uninstalling an existing app erases its local data.

### CUDA on Windows

An NVIDIA driver alone does not supply the libraries required by the [faster-whisper GPU backend](https://github.com/SYSTRAN/faster-whisper#gpu): **CUDA 12 cuBLAS and CUDA 12-compatible cuDNN 9**. A missing `cublas64_12.dll` is a runtime-library problem, not a damaged speech model.

To build with a private GPU runtime:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/build_windows.ps1 -Cuda
```

`-Cuda` installs pinned NVIDIA wheels from `worker/requirements-cuda.txt` into this project's environment. Packaging includes their DLLs and licence metadata under `preparation_runtime/_internal/`. CPU-only environments do not install these large optional packages; once installed, subsequent packaging includes them automatically. For development without packaging, use `scripts/setup_worker.ps1 -Cuda`.

The worker registers its private DLL directories and preloads cuBLAS/cuDNN before starting GPU inference. Search-path changes apply only to the worker process; no global PATH changes or unrelated Python installation are needed. Compatible system libraries on PATH or under `CUDA_PATH/bin` / `CUDNN_PATH/bin` remain supported. CPU inference does not initialize the CUDA loader.

Use **Device: cuda**, **Precision: float16** with a compatible NVIDIA GPU/driver. Missing or unloadable GPU libraries produce a setup error rather than silently switching to CPU. NVIDIA's component licences apply; review their redistribution terms before publishing GPU-enabled bundles.

### Redistributing Windows builds

`build_windows.ps1` collects native/Python/Flutter dependency notices and matching LGPL FFmpeg/PyAV build inputs before compiling. Runtime notices and component terms are under `preparation_runtime/_internal/THIRD-PARTY-LICENSES/`.

Publish `dist/<version>/DoBooks-<version>-ffmpeg-lgpl-source.zip` at the release URL recorded in that directory's manifest, alongside the Windows binary ZIP. It contains matching FFmpeg/PyAV source, patches, checksums, build configuration and rebuilding instructions. Shared FFmpeg libraries remain replaceable; no application-wide restriction overrides LGPL replacement/relinking rights. The collector's `unresolved_terms` identifies publisher review obligations; collecting notices is not legal approval or an application licence assignment.

Windows executables are not Authenticode-signed. Android release builds currently use a development signing key, not a store-production key; neither package is a store release.

## Preparation CLI

```powershell
worker\.venv\Scripts\python.exe worker\prepare.py --download-model tiny --model-directory C:\models
worker\.venv\Scripts\python.exe worker\prepare.py --request request.json
```

The download above creates `C:\models\tiny`. A request contains:

```json
{
  "ebook": "C:/books/title.epub",
  "audio": ["C:/books/01.mp3", "C:/books/02.mp3"],
  "output": "C:/books/title.abook",
  "model": "C:/models/tiny",
  "language": "en",
  "device": "cpu",
  "computeType": "int8"
}
```

The worker emits UTF-8 JSONL progress, an explicit error with nonzero exit status, or a final `done` event. Inference uses local model files only. CUDA requires the private runtime described above or compatible system CUDA/cuDNN libraries, plus an NVIDIA driver; unsupported settings fail rather than silently changing devices.

For English timing from the command line, run `worker\runtime\prepare\prepare.exe --download-model small.en --with-english-timing --model-directory worker\models` once. Set the request's `model` to the local `worker/models/small.en` directory. The worker checks for the companion `wav2vec2-base-960h/model.onnx` beside the Whisper directory, or at the optional `englishTimingModel` path. It verifies the model digest before use. The second pass activates for `en`, for `auto` with an English-only model, and for confidently detected English chunks with a multilingual model. Inference stays offline. The standard Windows package runs the second pass on the CPU even when Whisper uses CUDA.

For a personal portable Windows copy, keep the full app folder together. You can put the two model folders under `models` beside `audiosubs_reader.exe`. The app prefers existing per-user downloads and can use the portable files without downloading them again. Public build scripts still package the worker separately from model weights. The preparation log confirms English timing and reports any MP3 seek tables removed. No source audio is rewritten.

For existing word-level timing, optional `transcript` names a UTF-8 JSON file containing one array per audio track, in the same order. Each word is `{"word":"Example","start":0.1,"end":0.6}`, with seconds relative to its track. This preserves supplied timestamps and bypasses both speech models. Ebook alignment still runs.

## Format and storage

`.abook` is a ZIP with schema-versioned `book.json`, relative `audio/` paths and `images/`. The manifest holds semantic blocks/inline runs, track durations, and word cues with track-local millisecond timestamps and block-local UTF-16 character offsets. No absolute Windows media paths travel to Android.

Imports stream audio to app-owned storage off the UI isolate, validate referenced assets and cue ranges, and reject unsafe paths, symbolic links, duplicate paths and incomplete packages. A provider-only Android URI is streamed into a temporary local package first. Reimporting the same book ID preserves the existing local copy and progress. Keep enough storage for the package, expanded audio, and temporary import copy.

Each device keeps a local position by book ID. On a personal server with `--sync-progress`, paired DoBooks clients from 0.8 onward synchronize the track and offset of matching books. Speed, appearance and offline copies stay local. See [shared positions and conflict handling](REMOTE_LIBRARY.md#shared-positions). Existing per-book `progress.json` is migrated and removed on access, so older downgraded apps cannot see migrated resume positions. Removing a remote server or downloaded copy retains progress; uninstalling/clearing Android app data removes the private library and progress. Keep the original `.abook` elsewhere. See [remote-library storage and downgrade limits](REMOTE_LIBRARY.md).

## Boundaries

- **DRM-free, reflowable EPUB** is the preparation format. Headings, paragraphs, bold/italic/underline, list items, quotations, line breaks and supported illustrations are retained. Safe SVG images are rasterized to PNG. Publisher stylesheets/fonts, exact page layout, complex tables and fixed-layout fidelity are not reproduced. Convert other ebook formats to DRM-free EPUB first; DRM removal is not provided.
- Audio selection accepts MP3, M4B, M4A, WAV, FLAC, OGG and AAC. Preparation uses PyAV; playback uses native platform decoders, so recognition of an extension does not guarantee that a particular encoding will play. Native failures are displayed.
- Precision matches recognized speech conservatively. Ambiguous passages, narration additions, different editions and recognition errors can leave gaps. Precision coverage measures the fraction of recognized words matched.
- The English timing path processes 180 seconds at a time. Whisper clips split near quiet spots and retain the audio timeline. A second recognizer checks nearby words against acoustic letter peaks and can recover missing matches between anchors in the same track. This avoids applying one timing offset to an entire book.
- Standard preparation uses 90-second chunks. It trims early highlights after clear pauses and can delay a chunk by up to 120 ms when several gaps show a consistent lead. Word boundaries remain estimates.
- On Android, a coarse MP3 seek table can make playback diverge from its reported position after seeking or resuming. For verified constant-bitrate MPEG-1 Layer III tracks with a supported LAME Info header, packaging omits that optional table and updates the tag checksum. The encoded frames are copied unchanged. Variable-bitrate and unrecognized formats are copied as supplied. Existing packages need rebuilding to benefit from this change.
- Chapter names come from the EPUB 3 navigation table or EPUB 2 NCX, including links to sections within a file. The importer also uses headings, groups untitled continuations and falls back to readable section labels. Existing packages retain the chapter names and timings stored when they were prepared.
- EPUB limits: 20,000 entries, 128 MiB per expanded entry and 512 MiB total expanded content. Reader packages allow 100,000 entries, a 64 MiB manifest and 64 GiB expanded content.
- Android is a player only. Windows can keep playing while unfocused. Preparation still requires the Windows application or worker to stay open.
- Windows debug runs currently emit a native-thread event-channel diagnostic from `audioplayers_windows` 4.4.1. It is not suppressed; treat it as an upstream stability risk.
- Packaged Windows builds include collected third-party notices and publish corresponding LGPL source beside the binaries. Their component-specific redistribution terms still apply; this repository does not assign an application licence.

## Checks

```powershell
flutter analyze lib test
flutter test test
worker\.venv\Scripts\python.exe -m unittest discover -s worker/tests
```

Runtime verification used real two-track narrated WAV audio and an EPUB with inline emphasis and a multi-screen paragraph. Source and standalone packaged workers produced portable books with 54 recognized words anchored to ebook text. Windows and an Android x86_64 emulator exercised native playback, visible-word following, manual-scroll/resume-follow, sentence highlighting, speed changes, automatic track advancement, and persisted resume. Physical ARM64 hardware was not exercised.

The v0.2.0 native runs additionally exercised live dark mode, serif font/size changes, custom highlight-color validation and underlining, visible-word following after those changes, whole-book clocks, paused cross-file seeking/skipping, switching to a file-local clock, and persisted appearance/playback speed. The displayed reader and Appearance dialog/sheet were visually checked on both platforms.

Native completion/replay checks on both platforms verified that the completed book clock remains at its final endpoint despite late decoder position resets, and that replay and subsequent cross-file seeking receive position updates normally.

The v0.3.0 native runs exercised fullscreen while narration was playing, text-only rendering, unchanged book viewport during control reveal/hide, mouse/touch auto-hide, dialog hold/release, and manual-scroll/paused-state preservation. Windows checks compared real monitor/window rectangles and styles and verified exact normal-window and maximized restoration. Android checked native system-bar transitions and Back leaving fullscreen before normal reader close. Widget regressions cover display errors, first-Back behavior, stable overlays and accessible-navigation controls. Physical ARM64 devices and monitor/DPI topology changes were not exercised.

The v0.4.0 PC run selected Standard, Wide and Full width through Appearance, verified the original margins could be restored, and checked full-width text in actual fullscreen. It also selected Bold through the UI, verified a visible bold spoken-word span without a color fill, and reopened saved preferences. Changing either setting kept the current word visible and left paused playback unchanged. Regression tests cover narrow-screen fitting, persisted choices, legacy appearance files, ebook formatting and existing heavier font weights.

Windows preparation was also exercised through native EPUB, multi-audio and output-folder dialogs, invoking its bundled worker and importing the result. An Android release APK was separately exercised with the real document provider and observed playing highlighted text after automatic track advancement. Disposable fixtures and UI-driving scripts are not shipped. Permanent tests cover package safety, alignment ambiguities/omissions, Unicode ranges, formatting, contrast, atomic preference persistence, highlight boundaries and whole-book timeline boundaries.

CUDA was verified on the RTX 5080 with driver 617.42, the local large-v3 model, and float16 inference. Earlier source/packaged/deployed runs used only Windows system directories on PATH with CUDA_PATH/CUDNN_PATH unset, demonstrating private-runtime loading. The final LGPL-runtime packaged worker also transcribed the two-track fixture and anchored all 54 recognized words. This short smoke did not transcribe the user's full audiobook.

The v0.5.0 native PC run verified bold combined with background color, underline and text color, plus bold alone and color without bold. It also verified migration from the previous bold-only choice, saved combined settings, unchanged playback position and visible-word following. All 31 tests passed, covering light/dark contrast and preservation of ebook emphasis. The final Android APK was upgraded over v0.4.0 on an API 35 x86_64 emulator: old bold-only settings migrated correctly, real narration displayed bold text with a gold background, and both choices persisted after a process restart. Physical ARM64 hardware was not exercised.
