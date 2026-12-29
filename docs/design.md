# Novrin Photos for Mac: first version

A private photo library over folders the user picks. For somebody who is not technical: pick a folder, look, find, tidy up.

Not in this version: Apple's Photos library (it is neither read nor changed), who is who on pictures, maps and names of places, deleting outside the duplicate review, retouching, cutting videos, syncing, sharing, Windows and Linux.

## Safety rules

These come before every feature. When a rule and a feature disagree, the feature goes.

1. **Originals are never changed.** Files are opened for reading only. The app writes into the user's folders in three cases only, each asked for: an import, an export, and a move to the Trash with its undo. What the user does to a picture (album, tag, caption, edit) stays in the app's own library.
2. **Only picked folders are read.** Links are not followed. Hidden folders, packages (also `.photoslibrary`) and folders of macOS are left out.
3. **Deleting means the Trash**, exists only in the duplicate review, and never takes the last copy. See "Moving to the Trash".
4. **What the user made is not lost.** A picture that is not found, or whose disk is away, keeps its albums, tags and edits. A damaged or newer library is never overwritten.
5. **Files come from strangers.** They are taken apart by a helper that macOS locks in, with limits on size, time and memory. One bad file never stops the rest or takes the app down.
6. **A disk that does not answer** holds up only its own pictures.
7. **No network.** The app has no code that uses it. Pictures that are only in iCloud are listed, not fetched.
8. **Honest words.** Things in pictures are guesses of macOS. Hiding is no protection. The library is not encrypted by the app.

## What is read

| Kind | Files |
|---|---|
| Pictures | `jpg jpeg jpe heic heif hif png tif tiff gif webp avif bmp jp2 jxl` |
| RAW, as far as this macOS reads them | `dng cr2 cr3 crw nef nrw arw sr2 srf raf rw2 rwl orf pef srw 3fr fff iiq erf mrw mos dcr kdc x3f` |
| Videos | `mov mp4 m4v 3gp avi mts m2ts mpg mpeg` |

The ending says whether a file is looked at; what it is, macOS decides from its contents. Limits: pictures 600 MB and 250 million dots, videos of any size (they are not read whole), a million files for each folder, 60 folders deep. What cannot be read is listed with the reason.

A **Live Photo** is a picture and a short video in one folder with the same mark inside (Apple's content identifier). It is shown as one item, and both files are treated together. The same name alone is not enough.

**Date**: when the picture was taken, as the camera's clock showed it. It is kept without a time zone, so a day stays that day on every Mac. Without such a date the older of the file's two dates counts, and the app says so.

## Parts

| Target | What |
|---|---|
| `PhotosCore` | everything without a window |
| `NovrinPhotos` | the window, and the helper with `--reader` |

| In Core | Does |
|---|---|
| `Rules`, `Walker` | which files and folders; lists and opens them, step by step, without following a link |
| `Reader`, `ReaderHost` | the locked helper and its keeper |
| `Looker`, `Likeness`, `Developer` | in the helper: preview, data, recognition, comparing marks, edits |
| `Library` | the user's work and the list of pictures (SQLite) |
| `Cache` | previews, search words, comparing marks (SQLite); can be made again |
| `Engine` | keeps the two in step with the folders |
| `Shelf`, `Filter`, `Places` | the list in memory: order, days, filters, smart albums, groups of places |
| `Notes` | albums, tags, captions, edits, and their export |
| `Twins`, `Bin` | groups of duplicates; the Trash and undo |
| `Landing`, `Transfer` | checked writing; import and export |
| `Samples` | invented pictures for tests |

In the window `Grid` draws only what can be seen, with layers that are used again; `PhotosModel` keeps slow work off the main thread, on a queue for each kind.

## The helper

The app starts itself again with `--reader`, inside `sandbox-exec`: no network, no writing, no other programs, no reading of `/Users`, `/Volumes`, `/Applications` or temporary folders. The app opens a picture itself and hands its contents over through a pipe. For a video, which is too large for that, a helper of its own is started that may read exactly this one file. Answers are checked: sizes are limited, previews are small JPEGs the helper made itself, large views come as bare dots.

It is ended after 40 s for a look, 90 s for recognition, or with more than 5 GB of memory. A file that ends it twice is listed and left alone until it changes or the user presses "Look Again". When a file cannot be read, the app looks whether its folder is still there; if not, the file gets no blame and waits. When the helper cannot work at all, no file gets the blame: the app says so and waits.

Text recognition needs models macOS prepares once in `~/Library/Caches`. Only for that a helper may write to that one folder, and it gets an invented picture.

Videos are played by Apple's player inside the app, after the helper was able to read them.

## Where things are kept

`~/Library/Application Support/Novrin Photos/`, folders `0700`, files `0600`:

```
library.sqlite          folders, pictures, albums, tags, captions, ratings, edits, what went to the Trash
Safety copies/          one for each day with changes, also when the app stays open; the last seven
settings.json
Cache.noindex/cache.sqlite   previews, words, comparing marks; not in Time Machine
```

- **Written safely.** SQLite with a log and `synchronous=FULL`; each step is whole or not there.
- **Newer version**: opened by an older app, the library is left as it is, and the app says so and does nothing.
- **Damaged**: nothing is overwritten. The window offers the newest safety copy that is sound, or an empty library. Either way the damaged file is renamed and kept.
- **The cache** is thrown away when damaged, and made again.
- **Not encrypted.** It holds small previews and the words in pictures. The user's account and FileVault protect it, nothing else.
- **Export of everything the user made** as one JSON file: albums, favourites, ratings, tags, captions, edits, each with path, size and SHA-256 of its picture.

A folder that is taken out leaves the grid. What the user noted about its pictures stays in the library, and is there again when the same pictures are added again. "Forget" under Not Found deletes it, after a question.

## Known again

Each picture has a row of its own for its whole life; albums point to the row, not to the path.

1. Same path, size, time: the same picture.
2. Not at its path, but the same file number, size and time elsewhere in the folder: it was moved or renamed.
3. Contents (SHA-256; for videos size and three samples) equal to those of a picture that is not found: it is that picture, also on another disk. The row moves there with everything the user noted. This only happens when the new file has no notes of its own.
4. Same path, other contents: when it looks alike or has the same moment of taking, it was edited elsewhere and keeps its notes. Otherwise it is another picture that took the name; the old one becomes "not found" with its notes.

A **folder** is known by its disk's UUID, its place on that disk and, where the disk has lasting numbers, its file number. `st_dev` is never kept. A disk that comes back under another name is found again.

**Away** is not **not found**. While a folder cannot be opened, or a part of it cannot be listed, nothing in it is marked as missing. Pictures of a disk that is away stay in the grid and in albums with their previews and a small mark. Only a file that is missing from a complete listing is "not found". Without notes it leaves the grid, and after 30 days the library.

Changes are noticed through FSEvents and by listing at each start.

## Duplicates

**Exact copies** have the same SHA-256 over the whole file. The name and the date of the file may differ. A Live Photo and the same picture without its video are not equal: the one with the video is always the one suggested to keep, and the app refuses to trash the only copy that has the video.

**Look-alikes** show nearly the same picture: another size, saved again, slightly changed, or two shots of one moment. For each picture the helper works out, from the upright picture:

- 64 bits of its coarse pattern (DCT) and 64 bits of its brightness steps;
- a 32 × 32 grey miniature and an 8 × 8 one in colour.

Two pictures are alike when the bits are near (at most 10 and 14 apart), the shape differs by at most 3 %, and the miniatures match (correlation at least 0.96 in grey, and near in colour). Pictures with almost no detail, such as a white page, are never compared. A RAW file and the JPEG of the same shot, by name and folder, are never called look-alikes. Every picture in a group is alike to the one suggested to keep, not just to a neighbour. Videos are only compared exactly.

Look-alikes come in two sorts, shown apart:

- **Same picture, saved differently**: the fine lines match too, compared once more at 128 × 128, edges only (at least 0.6), and so do the recognised words and all numbers.
- **Similar shots**: the lines or the words match, but not both. Two copies of one form with other sums are here. When neither matches, the pictures are in no group.

A group is only about the contents that were compared. Each group keeps their SHA-256; when a picture in it changes, the page says so, and the app does not move anything on the word of that picture.

**Which to keep.** Exact copies: the one with the Live video, then the one with notes, then the one whose name does not look like a copy, then the older file, then the shorter path. Look-alikes: favourites and rated pictures first; then by dots and sharpness together. Sharpness is measured after bringing all to the same size, so that an enlarged picture does not win. The reason is written beside it. Sharp is not the same as good, and the app says that the user decides.

**Nothing is marked at first.** The user marks pictures one by one, or presses "Mark the others" for a group. For all groups at once this exists for exact copies only.

### Moving to the Trash

One picture after another, and each is checked right before it goes:

1. In every group at least one picture is kept, and it must be there now. A disk that is away cannot vouch for a copy.
2. Exact copies: both files are read again in full and must be equal. Look-alikes: both must still be what the user saw (same SHA-256).
3. The two must not be the same file under two names or through two connections to one server. Disk and number tell most cases; afterwards the kept file is looked at once more, and if it went too, the other is put back.
4. The plan is written into the library first, then the file goes to the Trash with macOS's own call. Where a disk has no Trash, it stays. When the library cannot write where the file is now, the file is put back. After a crash in between, the next start finds the file by its number and takes the notes over.
5. What is in the Trash must be the file that was checked, else it is put back.

The number of files is in the question before. Notes go over to the kept picture where it has none: albums, tags, favourite, rating, caption, and between exact copies the edit. A caption, rating or edit that could not go over stays with its picture, and after "Remove from List" under Not Found. **Undo** puts the files back under their names without overwriting anything, and takes the carried notes away again; it also works after a restart, as long as the files are in the Trash. The list has no end date.

## Edits

A list of numbers for each picture: quarter turns, straighten (15° either way), crop, light (exposure, contrast, highlights, shadows), colour (warmth, tint, saturation). The helper draws them with Core Image, always from the original. "Back to the original" removes the list. Straightening zooms in just enough that no empty corner shows. The editor closes only once the edit is kept, and quitting with open changes asks first.

## Import

From a folder or card into a picked folder, in `2026/2026-12-29`. Each file is read once and hashed, written under a temporary name, sent to the disk, read back from the disk and compared; only then it gets its name, and never one that is taken. What the library has already with equal contents, checked by reading it again, is not copied. At the end the app lists what was copied and checked, what was there already, and what did not work. What was left out on purpose is listed too: hidden files, libraries of other apps, other disks inside. The source is only read; the app never erases a card, and says "do not erase" when anything failed or was left out.

## Export

Copies into a folder the user picks: the original file as it is, or JPEG, HEIC, PNG or TIFF with a longest side, with edits. Date and camera are kept if wanted, the place only if wanted; serial numbers, names, comments and maker's notes never. The original as it is keeps all its hidden data, and the window says so. Videos only go out as they are. Nothing is overwritten.

## Search

All words of the question must fit; a word also finds longer ones (`rent` finds `rental`). Looked through: name, folder, camera, tags, caption, date (year, month in English and the Mac's language), the words in the picture (Apple's text recognition) and things in it (Apple's picture classification, about 1,300 English words, only those it is fairly sure of). Kinds, folder, camera, rating, favourites, dates, place and number of faces are filters as well, and the rules of smart albums.

**Faces** are counted with Apple's face detection, no more. Apple offers no public way to tell whose face it is, so people are not grouped.

**Places** are the coordinates in the picture, grouped by nearness (about 1 km or 25 km). No names, no map: both need a network or a large download.

## Limits, measured

On one Mac with Apple silicon, with made-up entries and small invented files:

| With 100,000 pictures in the library | |
|---|---|
| putting them in order, finding the days | 14 ms, 29 ms |
| filter by camera; search | 89 ms; 10 ms |
| groups of places | 0.3 s |
| look for duplicates | 3.0 s |
| read the library at the start; safety copy | 85 ms; 82 ms |
| make the search words again after the cache was lost | 6 s |

The first look at 3,000 small files took 27 s, about 110 a second; real pictures from a camera are much larger and take longer. Their previews need 39 MB, so about 1.3 GB for 100,000. Listing them again takes 9 ms.

With each new version macOS needs about a minute to get its recognition ready. When that fails, it is tried again after a minute, then every ten minutes.

## Later

Apple's Photos library (reading through its own interface, with permission), own names for places, people, deleting single pictures, more edits, maps from a file the user downloads, Windows and Linux.
