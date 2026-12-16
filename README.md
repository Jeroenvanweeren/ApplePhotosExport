# ApplePhotosExport

`photos-export` is a command-line tool for macOS. It exports a whole **Apple Photos library** to an
ordinary folder on disk. It exports the **original files at full resolution**, keeps all their
metadata, and recreates the **folder and album structure** from Photos as real directories.

It is a native Swift program built on Apple's PhotoKit framework. It has no runtime dependencies;
[exiftool](https://exiftool.org) is optional.

> The tool's own messages (help text, progress, log) are in **Dutch**. This README is in English.

---

## Contents

- [Why this tool?](#why-this-tool)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
- [Command-line options](#command-line-options)
- [Output layout](#output-layout)
- [Metadata](#metadata)
- [Resuming, retries and errors](#resuming-retries-and-errors)
- [Log file](#log-file)
- [Exit codes](#exit-codes)
- [Limitations and drawbacks](#limitations-and-drawbacks)
- [Troubleshooting](#troubleshooting)
- [How it works](#how-it-works)
- [Project structure](#project-structure)
- [Releases and changelog](#releases-and-changelog)
- [License](#license)

---

## Why this tool?

Compared with *File › Export* in the Photos app:

- **Album structure.** The Photos app exports everything into one flat folder, or one album at a
  time. `photos-export` recreates your full folder and album hierarchy as directories in one run.
- **Root folder.** The Photos app has no way to export only the photos that are in no album.
  `photos-export` puts exactly those in the root folder, so photos are not duplicated there.
- **Resuming.** The Photos app starts over if a large export is interrupted. `photos-export`
  continues where it stopped and skips files that are already done.
- **iCloud.** With "Optimize Mac Storage", the Photos app has to download every original during the
  export, with no progress or speed per file and no retry when a download hangs. `photos-export`
  downloads originals in parallel, shows speed and ETA, retries stalled downloads and logs what
  failed.

`photos-export` is built for one job: **a complete, browsable, resumable copy of your library on
disk**, organised the way you organised it in Photos.

## Features

| | |
|---|---|
| **Full-resolution originals** | Exports the original file you imported, not an edited render and not a preview. |
| **Original format** | HEIC stays HEIC, JPEG stays JPEG, RAW stays RAW, PNG stays PNG. Nothing is converted. |
| **No Live Photo videos** | By default the `.mov` half of a Live Photo is not exported; you get only the still image. Use `--include-live-videos` to export it next to the photo. |
| **Album structure** | Folders and albums from the Photos sidebar become directories, e.g. `Travel/Italy 2024/`. |
| **One copy per album** | A photo in three albums is written into all three album directories. |
| **Clean root folder** | By default only photos that are in **no** album go to the root of the export; photos that are already in an album are not repeated there. Use `--no-clean-root` to put *every* photo in the root as well. |
| **APFS clones** | On APFS volumes the extra album copies are clones, so they use no extra disk space. |
| **iCloud download** | If an original is only in iCloud, it is downloaded automatically. |
| **Metadata kept and completed** | By default all existing EXIF/GPS/XMP data and maker notes are kept, and information that exists only in Photos (adjusted date or location, title, caption, keywords, favourite) is added without loss. Use `--strip-metadata` to remove all metadata instead. |
| **Resumable** | Run the same command again: finished files are skipped. Half-written files are never left at their final name. |
| **Retries** | A failed file is retried up to 16 times by default, and stalled iCloud downloads are detected. Set 0–256 retries with `--retries`. |
| **Progress bar** | Shows percentage, items, bytes, live download speed and ETA. |
| **Dry run** | Shows the album tree, counts, disk space needed, free space and the amount to download from iCloud, without writing anything. |
| **Log file** | Records errors, warnings, messages from macOS itself and statistics per run. Successful exports are not logged. |
| **Stays awake** | Prevents idle sleep while it runs. |

## Requirements

- macOS 13 or later (developed and tested on macOS 26), Intel or Apple silicon.
- Only to build from source: the Xcode Command Line Tools (`xcode-select --install`).
- The **Terminal** app, or another terminal app that may access Photos. See
  [Limitations](#limitations-and-drawbacks).
- Optional, recommended if you have RAW files: `brew install exiftool`.

## Installation

### Download a release (recommended)

1. Download `photos-export-<version>.zip` from the
   [Releases page](https://github.com/Jeroenvanweeren/ApplePhotosExport/releases).
2. Unzip it. The folder contains:
   - `photos-export`, the tool, which runs on both Apple silicon and Intel Macs;
   - `README.pdf` and `README.txt`, this documentation;
   - `CHANGELOG.txt`, what changed in each version;
   - `LICENSE.txt`.
3. In Terminal, go to that folder and allow the tool to run.

   The tool is not notarized by Apple, so macOS blocks it the first time. This command removes that
   block:

   ```bash
   xattr -d com.apple.quarantine photos-export
   ```

   Alternatively, try to run it once, then choose *Allow Anyway* in
   *System Settings › Privacy & Security* and run it again.
4. Check that it works:

   ```bash
   ./photos-export --version
   ```

Optionally, copy it to a folder on your `PATH` so you can run it from anywhere:

```bash
cp photos-export /usr/local/bin/
```

### Build from source

```bash
git clone https://github.com/Jeroenvanweeren/ApplePhotosExport.git
cd ApplePhotosExport
./build.sh
```

`build.sh` does three things:
- it compiles the sources for this Mac;
- it embeds `Info.plist`, which holds the privacy descriptions macOS asks for and the version;
- it signs the binary ad hoc.

`./build.sh --universal` builds a binary for both Apple silicon and Intel instead.

## Usage

```
photos-export <destination> [options]
```

**1. Do a dry run first.** It reads the library and writes nothing:

```bash
./photos-export ~/Pictures/Photos-export --dry-run
```

The dry run prints a summary like this:

```
  Mappen in Foto's:        4          (folders)
  Albums:                  57
  Foto's in bibliotheek:   23410      (photos in library)
    waarvan in album(s):   8120       (in one or more albums)
    waarvan zonder album:  15290  → hoofdmap   (in no album → root folder)
  Bestanden totaal:        26988      (files, counting album copies)
  Al geëxporteerd:         0          (already exported)
  Nog te doen:             23410 foto's, 26988 bestanden

  Opslag (schijf "Macintosh HD")
    Benodigde schijfruimte:   212.4 GB  (disk space needed)
    Vrij op schijf:           340.1 GB  ✓ genoeg
    Te downloaden uit iCloud: 180.2 GB  (21034 originals only in iCloud)
    Al op deze Mac:           32.2 GB   (already on this Mac)
```

After that it lists the full album tree with the number of photos in each album.

**2. Run the export:**

```bash
./photos-export ~/Pictures/Photos-export
```

The first time, macOS asks whether Terminal may access your photos. Click **Allow**. If titles,
captions and keywords are fetched (the default), macOS also asks whether Terminal may control
Photos. That step launches Photos if it is not running.

**3. Stop and resume whenever you like:**

- **Ctrl-C** once: stop after the downloads that are running now.
- **Ctrl-C** twice: stop immediately.
- To continue, run the **same command** again.

### Examples

```bash
# Photos and ordinary videos, 8 downloads at a time
./photos-export /Volumes/Archive/Photos --include-videos --jobs 8

# Byte-identical originals: do not touch the files at all
./photos-export ~/Pictures/Photos-export --no-metadata

# Remove all metadata (location, camera, dates, ...) from the exported photos
./photos-export ~/Pictures/Photos-export --strip-metadata

# Live Photos with their video, and every photo also in the root folder
./photos-export ~/Pictures/Photos-export --include-live-videos --no-clean-root

# Write the added metadata to .xmp sidecars instead of into the photos
./photos-export ~/Pictures/Photos-export --sidecar

# Everything, including shared albums, hidden photos and smart albums
./photos-export ~/Pictures/Photos-export --include-videos --include-shared --include-hidden --include-smart-albums

# Slow connection: wait up to 30 minutes for a stalled iCloud download, retry up to 32 times
./photos-export ~/Pictures/Photos-export --stall-timeout 1800 --retries 32
```

## Command-line options

```
photos-export <destination> [options]
```

`<destination>` is the folder to export to. It is required and is created if it does not exist; use
an empty folder, preferably on an APFS volume. **All options are optional.**

**Without any options you get:**
- photos only;
- Live Photos as still images (no `.mov`);
- photos that are in no album in the root folder, and every album as a folder;
- metadata kept and completed from Photos;
- 4 downloads at a time and up to 16 retries per file.

The options below change that. They are grouped by topic.

### What to export

| Option | Without the option (default) | With the option |
|---|---|---|
| `--include-videos` | Photos only | Photos **and** videos |
| `--include-live-videos` | Live Photo: still image only | Live Photo: still image **plus** its video, side by side (`IMG_1234.HEIC` + `IMG_1234.MOV`) |
| `--include-hidden` | Hidden photos are skipped | Hidden photos are exported too |
| `--include-shared` | Shared albums are skipped | Shared albums are exported to the folder `Gedeelde albums/`. Apple stores these in reduced resolution. |
| `--include-smart-albums` | Smart albums are skipped | Smart albums are exported as folders too |

### Root folder

| Option | Without the option (default) | With the option |
|---|---|---|
| `--no-clean-root` | The root folder holds only photos that are in **no** album | The root folder holds **every** photo. Photos that are in albums are then in their album folder *and* in the root. On APFS the extra copies take no extra space. |

### Metadata

Choose **one** of these three. Without an option, the first one applies.

| Option | What happens to the metadata in the exported photos |
|---|---|
| *(none)* — default | **Kept and completed.** Everything in the original is kept. What Photos knows but the file lacks is added: date, location, title, caption, keywords and favourite. |
| `--no-metadata` | **Kept as is.** Nothing is added; the files are byte-identical to the originals. |
| `--strip-metadata` | **Removed.** Dates, camera data, GPS, titles, keywords and the rest are removed. Orientation and colour profile are kept, so photos still display correctly. RAW files and videos are left unchanged. |

Two extra options apply only to the default ("kept and completed"):

| Option | Without the option (default) | With the option |
|---|---|---|
| `--sidecar` | Added metadata is written into the photo itself. A separate `.xmp` file is used only for formats where that is not possible. | Added metadata always goes into a separate `.xmp` file next to the photo. The photo itself is not changed. |
| `--no-photos-metadata` | Titles, captions and keywords are read from Photos. macOS asks for Automation permission, and Photos is opened. | They are not read. Date, location and favourite are still completed. |

### Downloads and retries

| Option | Default | Allowed values | What it sets |
|---|---|---|---|
| `-j N`, `--jobs N` | `4` | 1–16 | How many files are downloaded at the same time. More can be faster with iCloud. |
| `--retries N` | `16` | 0–256 | How many times a failed file is retried. `0` means one attempt only. The pause between retries grows from 5 s to at most 60 s. |
| `--stall-timeout SEC` | `600` (10 min) | 30 or more | After how many seconds without progress a download is abandoned and retried. |

### Other

| Option | What it does |
|---|---|
| `-n`, `--dry-run` | Shows what would be exported: the album tree, the numbers, the disk space needed and how much must come from iCloud. Writes nothing, not even a log. |
| `-h`, `--help` | Shows the help text. |

## Output layout

```
<destination>/
├── IMG_0001.HEIC                 ← photos that are in no album (all photos with --no-clean-root)
├── IMG_0001.MOV                  ← its Live Photo video (only with --include-live-videos)
├── IMG_0002.JPG
├── Family/                       ← a Photos folder
│   ├── Birthdays/                ← an album inside that folder
│   │   ├── IMG_0420.HEIC
│   │   └── IMG_0420 (2).HEIC     ← same file name, different photo
│   └── Holidays/
│       └── IMG_0420.HEIC         ← same photo, also in this album (APFS clone)
├── Gedeelde albums/              ← only with --include-shared
└── .photos-export/               ← state; keep it to be able to resume
    ├── names.json                ← which photo got which file name
    ├── export.log                ← errors, warnings and statistics per run
    └── tmp/                      ← temporary downloads (removed when done)
```

**Naming rules:**
- Files keep their original file name from Photos.
- Two different photos with the same name in one folder get ` (2)`, ` (3)`, … added.
- Album and folder names are made safe for the file system: `/` and `:` become `-`, and a leading
  `.` becomes `_`.
- Albums with the same name in one folder get ` (2)` added.
- **RAW+JPEG pairs:** both originals are exported side by side.
- **File dates:** the creation and modification dates of each file are set to the date the photo
  was taken.

## Metadata

The exported file **is** the original, so all embedded metadata is kept: EXIF, GPS, IPTC, XMP, Apple
maker notes, the HDR gain map and depth data.

Some information exists only in the Photos database, not in the file. When the file lacks such a
value, or Photos has a different one, the tool adds it:

| From Photos | Written as |
|---|---|
| Date taken (missing in the file, or changed with *Adjust Date & Time*) | `EXIF:DateTimeOriginal` and `OffsetTimeOriginal` |
| Location (missing in the file, or changed with *Adjust Location*) | `GPSLatitude/Longitude` (and altitude) |
| Title | `XMP-dc:Title` and `IPTC:ObjectName` |
| Caption | `XMP-dc:Description`, `IPTC:Caption-Abstract` and `EXIF:ImageDescription` |
| Keywords | `XMP-dc:Subject` and `IPTC:Keywords` (added to any keywords already in the file) |
| Favourite | `XMP:Rating = 5` (only if the file has no rating yet) |

**How it is written:**
1. With **exiftool** installed: exiftool writes it into the file. This works for JPEG, HEIC, PNG,
   TIFF and most RAW formats.
2. Without exiftool: macOS ImageIO writes it into JPEG, HEIC, HEIF, PNG and TIFF files. The image
   data is not re-encoded; this was tested to give identical pixels with the HDR gain map and maker
   notes intact.
3. Otherwise (for example RAW without exiftool), or with `--sidecar`: an XMP sidecar named
   `<file name>.<ext>.xmp`.

Use `--no-metadata` if you want files that are byte-identical to the originals.

### Removing metadata

`--strip-metadata` does the opposite of completing: it removes **all** metadata from every exported
photo. That includes dates, camera and lens data, GPS location, titles, keywords, ratings and Apple's
maker notes.

Two things are kept on purpose, because without them the photo would look different:
- **Orientation:** without it, portrait photos would display sideways.
- **Colour profile:** without it, colours would be wrong.

The image data, including the HDR gain map, is not re-encoded. ImageIO does the stripping for JPEG,
HEIC, HEIF, PNG and TIFF. Other image formats are stripped with exiftool, if it is installed.

**Not stripped:**
- **RAW files:** removing their metadata can make them unreadable.
- **Videos:** these are left unchanged.

When a photo could not be stripped, a warning is written to the log. The file system dates of
exported files are still set to the date taken; they are not stored inside the file.

## Resuming, retries and errors

- **Final names:** a file appears under its final name only once it is complete. Each copy is
  written as `*.photosexport-partial` first and then renamed in one step.
- **Skipping:** at start-up, files that already exist are skipped. `names.json` makes sure a resumed
  run uses exactly the same file names.
- **Leftovers:** remains of an interrupted run (temporary downloads and partial files) are cleaned up
  automatically.
- **Retries:** a failed file is retried up to `--retries` times (default 16). The pause between
  retries grows from 5 s to at most 60 s. After the last retry the file is reported as failed, and
  the next run tries it again. With `--retries 0` a file is tried once.
- **Changing options on an existing export:** options that add files take effect on the next run,
  for example `--include-live-videos`, `--no-clean-root` and `--include-videos`. Only the missing
  files are added. Options that change file contents (`--strip-metadata`, `--no-metadata`) only
  apply to files exported from then on. Files that are already there are not rewritten; export to a
  new, empty folder if you want them applied to everything.
- **Stalled downloads:** an iCloud download that makes no progress for `--stall-timeout` seconds
  counts as failed and is retried.

## Log file

Each export (not a dry run) adds to `<destination>/.photos-export/export.log`:

- a header with the start time and the exact command;
- the statistics, including the storage and iCloud estimate;
- **`FOUT`** (error): a file that failed after all attempts, with the reason and the Photos ID;
- **`WAARSCHUWING`** (warning): retries, metadata that could not be added, low disk space, Ctrl-C,
  and **messages printed by macOS itself** (marked `macOS:`);
- the summary, with the number of warnings and errors.

Successful exports are **not** logged. Every line has a time stamp:

```
2026-12-16 08:27:53  WAARSCHUWING ↻  Trips/IMG_0157.MOV: download staat al 600 s stil — nieuwe poging 2/3
2026-12-16 08:41:12  FOUT         ❌ Trips/IMG_0157.MOV: download staat al 600 s stil  [id C5B9…/L0/001, poging 3/3]
```

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Everything was exported, or there was nothing left to do. |
| `1` | One or more files failed, there is no Photos access, or the destination cannot be written to. |
| `2` | Invalid command line. |
| `130` | Stopped immediately with a second Ctrl-C. |

## Limitations and drawbacks

**Running it**
- **It must run from Terminal**, or another terminal app that may access Photos. macOS charges
  photo access to the app that *started* the tool. If that app has no Photos privacy description
  (some IDEs, AI assistants or automation tools), macOS kills the tool immediately ("abort", with a
  TCC crash report).
- Fetching titles, captions and keywords goes through AppleScript (JavaScript for Automation). It
  launches Photos, needs Automation permission and can take a while on very large libraries. Turn it
  off with `--no-photos-metadata`.
- The tool's messages are in Dutch.

**What is exported**
- **Originals only.** Edits made in Photos (crops, filters, adjustments) are *not* exported, and
  neither are rendered edited versions.
- **People (face) names** are not exported, because they cannot be read through Apple's public API.
- **Bursts:** only the key photo of a burst is exported, not every frame.
- **Not exported by default:** smart albums, hidden photos, shared albums, videos and Live Photo
  videos (see the options). Memories, Projects and Recently Deleted are never exported.
- **Shared albums** contain reduced-resolution copies by Apple's design. With `--include-shared` you
  get those copies, not full originals.
- **Videos** are exported as their original files, but no extra metadata is added to them.

**It is a one-way export, not a sync**
- If you rename an album in Photos, the next run creates a new folder; the old folder stays.
- Photos you delete in Photos are not removed from the export.
- Photos you remove from an album stay in that album's folder.

**Disk space**
- **Non-APFS volumes** (exFAT, HFS+, network shares) cannot use clones, so every album copy uses
  full disk space. The dry run takes this into account.
- **Your library disk** needs free space too: Photos may keep downloaded originals in the library for
  a while.

**Technical**
- **Undocumented PhotoKit properties:** file sizes (`fileSize`) and local availability
  (`isLocallyAvailable`) are read from properties that Apple does not officially document. They work
  on current macOS versions but could change. If local availability cannot be read, the dry run shows
  "unknown" instead of a wrong number.
- **Dates:** when a file has no time-zone offset, a difference of a whole number of quarter-hours (up
  to 14 hours) between the file and Photos is treated as a time-zone difference, not as a changed
  date. A date that was moved in Photos by exactly such an amount is therefore not rewritten.
- **Metadata changes the file:** adding metadata changes the bytes of the file (losslessly). Use
  `--no-metadata` if you need checksums that match the original.
- **Stalled downloads:** a download that is given up after `--stall-timeout` is not cancelled inside
  Photos; it may finish in the background. Its temporary file is cleaned up on the next run.
- **Not notarized:** the release binary is signed ad hoc, not with an Apple Developer ID, so macOS
  blocks it the first time (see [Installation](#installation)).
- **Destination folder:** use a dedicated folder. A file that already exists under an expected name
  is treated as already exported.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `zsh: abort` right after start | You started it from an app without Photos permission. Run it in **Terminal**. |
| "Geen toegang tot de fotobibliotheek" (no access to the photo library) | Open *System Settings › Privacy & Security › Photos* and allow your terminal app. |
| "Titels/bijschriften/trefwoorden niet opgehaald" (titles, captions and keywords not fetched) | Allow *System Settings › Privacy & Security › Automation › Photos* for your terminal, or use `--no-photos-metadata`. |
| Downloads stall or fail | Check that iCloud Photos is signed in and syncing (open Photos). Run again, or use `--stall-timeout 1800`. |
| Only JPEG, no HEIC | The tool never converts. Check in Photos (⌘I) which format the original has. Photos imported through Windows, Google Photos or iCloud.com, or taken with the camera set to "Most Compatible", are JPEG in Photos too. |
| Too little space | Export to a larger APFS volume. The dry run shows how much is needed. |

## How it works

1. **Albums:** reads the folder and album tree with
   `PHCollectionList.fetchTopLevelUserCollections`.
2. **Destinations:** works out every photo's destination(s): all its albums, or the root folder if it
   is in none.
3. **Original file:** picks the original resource of each photo (`.photo`, or `.alternatePhoto` for
   the RAW of a RAW+JPEG pair). It skips the rendered edit, and skips `.pairedVideo` (the Live Photo
   video) unless `--include-live-videos` is given.
4. **Download:** downloads the original with `PHAssetResourceManager.writeData(…)`, with network
   access allowed, so originals that are only in iCloud are fetched. Progress callbacks drive the
   speed and ETA display.
5. **Metadata:** adds missing metadata to the downloaded file (exiftool, ImageIO or an XMP sidecar),
   or removes it all with `--strip-metadata`.
6. **Placing the copies:** copies the file to each destination with `copyfile(COPYFILE_CLONE)`. On
   APFS this makes a clone. Each copy is written under a temporary name and then renamed.

## Project structure

```
Sources/
  main.swift       command line, planning, dry-run report, export loop, summary
  Export.swift     album walk, resource selection, iCloud download, copying, retries
  Metadata.swift   detecting and writing missing metadata (exiftool / ImageIO / XMP sidecar)
  Progress.swift   progress bar, speed and ETA
  Util.swift       console and log file, helpers
  Version.swift    the version number
Info.plist         privacy descriptions, embedded in the binary
build.sh           compiles (--universal: Apple silicon + Intel), embeds Info.plist, signs ad hoc
scripts/
  package.sh       builds the release zip (tool, README.pdf/.txt, CHANGELOG.txt, LICENSE.txt)
  readme-style.html  layout of README.pdf
.github/workflows/
  release.yml      build pipeline: build, test, package, publish the release
CHANGELOG.md       changes per version
```

## Releases and changelog

Every push to `main` and every pull request goes through the build pipeline
([`.github/workflows/release.yml`](.github/workflows/release.yml)) on a macOS runner. It:

1. builds a universal binary;
2. runs a smoke test (`--version`, `--help`, and a check that invalid options are refused);
3. packages the zip.

The zip can be downloaded from the workflow run as an artifact.

**To publish a release:**
1. Set the new version in `Sources/Version.swift`.
2. Add a section for that version at the top of [`CHANGELOG.md`](CHANGELOG.md):
   `## [1.1] - YYYY-MM-DD`, followed by the changes.
3. Commit, then tag and push:

   ```bash
   git tag v1.1
   git push origin main v1.1
   ```

The pipeline then checks that the tag matches the version and that `CHANGELOG.md` has an entry for
it; **a release without a changelog entry is refused**. If both checks pass, it builds the zip and
publishes it as a GitHub release, using that version's changelog section as the release notes. The
zip contains:

| File | Contents |
|---|---|
| `photos-export` | the tool, universal binary (Apple silicon + Intel), signed ad hoc |
| `README.pdf` | this README as PDF |
| `README.txt` | this README as plain text |
| `CHANGELOG.txt` | the full changelog |
| `LICENSE.txt` | the license |

To build the zip locally, you need pandoc (`brew install pandoc`) and Google Chrome (for the PDF).
Then run:

```bash
./scripts/package.sh
```

## License

Apache License 2.0. See [LICENSE](LICENSE).
