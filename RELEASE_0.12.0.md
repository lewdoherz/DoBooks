# DoBooks 0.12.0 Preview

## Find a chapter and keep your place

Tap the chapter name to search by title or number. On tablets and desktops, switch between chapters and books in the sidebar or collapse it for more reading space. Chapters with audio start at the first aligned word. Text-only sections open without moving the audio. **Resume following** returns to the narration.

Tap the label under the slider to choose the whole book, current chapter or current audio file. The book timeline marks chapter boundaries. Drag to preview a destination and release to seek. The chapter header estimates time left at your listening speed. When timings are missing, file time remains available.

## Listen at your pace

- Adjust playback from 0.5× to 3× in 0.05× steps. Use the moon button to pause after 5–60 minutes or at the end of a timed chapter.
- On Windows, Space plays or pauses, Left and Right skip 15 seconds and Ctrl plus either arrow changes chapters.
- Open **Aa** to try Classic, Sepia or Ocean in light or dark mode. Existing reading preferences carry over.

## Save passages across devices

Open the bookmark button or **More reader options → Saved passages** to save the current audio position. Select text to **Highlight** it or **Add note**. Tap a saved item to return, or use its menu to edit a note or remove it.

Passages save locally first. With a 0.12 server running `--sync-progress`, all paired devices on that personal library share the notes for the edition. Reopen the book online after offline edits. Two independently edited versions can both appear. Device reading backups include saved passages.

## Install and upgrade

- Extract the entire portable Windows ZIP and run `DoBooks/audiosubs_reader.exe`. Windows binaries are unsigned.
- On Android update the same variant in place. **DoBooks Preview** keeps a separate library from the standard app. Both APKs use a development signing key.
- Existing books need no conversion. Older servers retain their previous features and saved passages stay local until the server is upgraded. Update the Ubuntu backup script with the server to include passage records in encrypted backups.
- See the [library guide](https://github.com/lewdoherz/DoBooks/blob/v0.12.0/REMOTE_LIBRARY.md) and [Ubuntu instructions](https://github.com/lewdoherz/DoBooks/blob/v0.12.0/deploy/ubuntu/README.md).
