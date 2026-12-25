# DoBooks 0.14.0 Preview

## Organize your library

- Star a book to find it in **Favorites**. Filter the shelf by unread, in-progress or finished books.
- Open **Collections → New collection** and select books. A book can belong to several collections. Use the pencil beside a collection to rename it, change membership or remove it. The books stay in your library.
- Open **Edit book details** with the pencil on a book. In Reading desk, select the book first. Change its title, author or narrator. Add a series and an optional volume number. Open **Series** for reading order, including volumes like 1.5.
- **Choose cover** saves a resized copy inside DoBooks. You can move the original image afterward. **Use original cover** and **Reset text to original** let you revert the artwork and text separately.

Bookshelf and Reading desk now show series numbers, favorite stars and collection shortcuts. Shelf search includes original and edited titles and authors, narrators, series and collections.

## Keep edits across devices

Edits work offline and leave the original book, audio, alignment and reading position intact. **Library tools → Back up reading data** includes details and custom covers in the portable backup. Keep this file private. The backup limit is 32 MiB.

Update the server and clients to 0.14.0 and enable progress sync to share organization across paired devices. All paired devices with a compatible client can view and edit these records. If two devices change the same book offline, **Review edits** lets you choose which complete version to keep. Older servers continue to support their existing features and new edits stay on the device until a compatible server is available.

Server operators should update `backup.py` alongside the server to include the new records in encrypted backups. See the [library guide](https://github.com/lewdoherz/DoBooks/blob/v0.14.0/REMOTE_LIBRARY.md#book-details-and-collections) and [Ubuntu setup](https://github.com/lewdoherz/DoBooks/blob/v0.14.0/deploy/ubuntu/README.md).

## Install

Extract the entire Windows ZIP and run `DoBooks/audiosubs_reader.exe`. On Android, update the same variant in place. **DoBooks Preview** uses its own app ID and library. Windows builds are unsigned. Both APKs use a development signing key.

Existing `.abook` files need no conversion. Hybrid preparation is unchanged.
