# Upgrading to DoBooks 0.7.0

DoBooks is the new name for AudioSubs Reader. This update keeps the existing codebase, library format, book IDs, server protocol and device pairings. You can keep using your current `.abook` files.

## Windows

Close AudioSubs Reader and open `DoBooks/audiosubs_reader.exe`. If you are using the portable ZIP, extract the whole folder first. Windows shows **DoBooks** as the window title and file description. The app may ask you to review the updated component terms.

Keep using your existing Windows account. The app still reads `%APPDATA%\com.audiosubs\AudioSubs Reader` for books, progress, appearance, server connections and downloaded models. The portable ZIP omits speech models. A personal copy can also use a `models` folder beside the executable.

## Android

| Installed app | Update path |
| --- | --- |
| AudioSubs Preview from the previous local build | Install DoBooks Preview over it. The two builds use the same preview ID and signing key. |
| AudioSubs Reader from the archived 0.6.0 APK | Keep it installed. The current PC's development key differs from that APK's signer. Use DoBooks Preview alongside it or build the standard APK with the original key to update in place. |
| No prior installation | Install the standard DoBooks APK. |

**Do not uninstall an older app to resolve a signing mismatch.** Uninstalling deletes its private data. The standard and Preview apps have separate libraries and progress. Opening a book in the other app creates independent progress there.

## Remote libraries

Keep the same server configuration directory and host address. Existing paired clients and custom names continue to work. The default name for a new host is **DoBooks library**. New pairing requests use **DoBooks**. The standalone executable accepts the existing command-line flags.

## Compatibility checks

- Windows uses the original `CompanyName` and `ProductName` in `windows/runner/Runner.rc` to resolve the support directory. Changing either field requires a storage migration. The internal executable name and project identifiers remain stable.
- Android retains `com.audiosubs.audiosubs_reader` and the separate `.preview` suffix. Version code 7 follows version code 6. Both local APKs use this PC's development signing key.
- An isolated profile created with the previous reader code reopened in DoBooks with two local books, saved positions, appearance, a custom server name, an authenticated connection and a downloaded offline book. The previous reader reopened that profile and imported both Fast and Precision books prepared with DoBooks.
- On an Android 15 tablet emulator, an in-place Preview update preserved the two books, their exact positions, the dark theme and the sans typeface. The standard app opened with a separate empty library. The system media controls identified the upgraded app as DoBooks Preview.

New releases are published at [DoBooks](https://github.com/lewdoherz/DoBooks/releases). [AudioSubsReader](https://github.com/lewdoherz/AudioSubsReader) retains the earlier release history.
