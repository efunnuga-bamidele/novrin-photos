# Novrin Photos

A private photo library over the folders you pick. Your pictures stay where they are: nothing is moved, and nothing is copied into a hidden library.

- **Everything by day**, month or year, also with 100,000 pictures. Large view with zoom, information, videos and Live Photos.
- **Albums, favourites, stars, tags and captions**, and smart albums that fill themselves by simple rules.
- **Search** by date, folder, camera, tag, words in a picture and things in it. macOS recognises them on this Mac.
- **Places**: pictures taken near each other, by their coordinates.
- **Duplicates**: exact copies, the same picture saved differently, and similar shots, side by side, with a suggestion of which to keep.
- **Simple edits**: turn, crop, straighten, light and colour. The original stays as it is.
- **Import** from a card or folder, sorted by day. Each copy is read back and compared before it counts as done.
- **Export** in a size you choose, without the place unless you want it. **Slideshow**.

Reads JPEG, HEIC, PNG, TIFF, GIF, WebP and some more, common RAW files as far as your macOS reads them, and videos.

## Your pictures stay yours

- **Originals are never changed.** Files are only read. The app writes into your folders only when you import, export, or move duplicates to the Trash.
- **Nothing is chosen for deletion without you.** What you mark goes to the Trash after a question with the number of files. The app checks each file once more, never takes the last copy, and can put everything back while it is in the Trash.
- **A disk that is not connected** keeps its pictures in the library and in your albums.
- **No internet.** The app has no code that uses it.
- **Pictures are taken apart by a separate, locked part of the app.** A broken file is listed with the reason and stops nothing.
- **Only the folders you pick are read.** Links, hidden folders and Apple's Photos library are left out.

**What you should know**

- The library is not encrypted by the app. Small previews and the words in your pictures are kept in `~/Library/Application Support/Novrin Photos`. Whoever can use your Mac account can see them.
- **Hiding a picture is no protection.** It is only out of sight, and the file stays in its folder.
- Things and words in pictures are guesses of macOS and can be wrong. Look-alikes too: look before you mark.
- Faces are only counted. Apple offers apps no public way to tell who it is, so people are not grouped.
- Places have no names and no map. Both would need the network.
- Albums, tags and edits are in the app, not in your pictures. Settings can export them all as one file. A safety copy is made on each day with changes, a few minutes after the first start; the last seven are kept.
- The app does not erase a card after an import. Do that in the camera, once you have a second copy.

## Keys

| Key | Does |
|---|---|
| arrows, with ⇧ | go from picture to picture, select more |
| Return, Space | open large, and back |
| F | favourite |
| 0 to 5 | stars |
| I | information, in the large view |
| ⌘+ ⌘− ⌘0 | larger, smaller, whole picture |
| ⌘[ ⌘] | previous, next |
| ⌘T | tags |
| ⌘N | new album with the selected pictures |
| ⌥⌘E | edit |
| ⌘E | export |
| ⌘R | show in Finder |
| ⇧⌘S | slideshow |
| ⌘F | search |
| ⇧⌘O, ⇧⌘I | add a folder, import |
| ⌘1 to ⌘5, ⌘, | the pages, settings |

## Limits

- Single pictures cannot be deleted in the app, only duplicates. "Show in Finder" leads to the file.
- Apple's Photos library is not read. Pictures that are only in iCloud are listed, not fetched.
- With a new version macOS needs a minute or two to get its recognition ready. The rest works meanwhile.
- Pictures up to 600 MB and 250 million dots. Exported videos are not changed: the place in them stays, and the window says so.
- It has been tried on one Mac with Apple silicon, with invented pictures only. It has not been tried with real camera RAW files, a real card, a server, on Intel or on other Macs. The download is for Apple silicon only.

All rules and the measured speed are in [docs/design.md](docs/design.md).

## Install

Needs macOS 14 or later and Apple silicon. The app is not signed with a paid Apple account, so macOS blocks it the first time. Try to open it once, then choose **Open Anyway** in System Settings, Privacy & Security. It does not become the standard app for any file.

## Build

- `macos/Sources/PhotosCore`: folders, library, duplicates, edits, copies, without the window.
- `macos/Sources/NovrinPhotos`: the app. It uses `novrin-kit`, which must be in the folder next to this one.

```bash
cd macos && swift test
```

```bash
macos/package.sh
```

The app and the disk image are then in `macos/dist`. The tests work only with invented pictures in temporary folders. One of them moves a single invented file to the Trash and back.

For trying things out, in a debug build only. Without one of these settings a debug build does not start:

| Setting | Does |
|---|---|
| `NOVRIN_DATA=<folder>` | keeps the library and settings there |
| `NOVRIN_DEMO=1` | keeps everything in a temporary folder of its own, with invented pictures |
| `NOVRIN_SNAPSHOT=<folder>` | draws the window into files and quits; `NOVRIN_SCENES` names the scenes, such as `grid,viewer,duplicates`, `NOVRIN_SIZE` is `1240x780`, `NOVRIN_LOOK` is `light` or `dark` |
| `NOVRIN_SELFTEST=<empty folder>` | drives the app with invented pictures through its buttons, menus and keys, kills a second one at work, and ends with code 0 when all was right. Real mouse clicks are not in it |
