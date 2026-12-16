# Changelog

All notable changes to `photos-export` are listed here, newest first.
Every release must have an entry here: the release pipeline will not publish a version that is
missing from this file. The format follows [Keep a Changelog](https://keepachangelog.com).

## [Unreleased]

### Fixed
- README.pdf: option names in the tables no longer break in the middle of a word.
- README.txt: tables now wrap within 100 characters instead of running to very long lines.

## [1.0] - 2026-12-16

First release.

### Added
- **Export:** exports the whole Apple Photos library as original, full-resolution files in their
  original format (HEIC, JPEG, RAW, PNG, …), and recreates the folder and album structure from
  Photos as directories.
- **Albums and root folder:** a photo that is in several albums is saved once per album; on APFS the
  extra copies are clones that use no extra space. Only photos that are in no album go to the root
  folder; `--no-clean-root` puts every photo there as well.
- **iCloud:** originals that are stored only in iCloud are downloaded automatically.
- **Metadata:**
  - Metadata is kept, and completed from Photos: date, location, title, caption, keywords and
    favourite. This is done without loss, with exiftool, ImageIO or an `.xmp` sidecar.
  - `--no-metadata` keeps files byte-identical to the originals.
  - `--strip-metadata` removes all metadata, keeping only orientation and colour profile.
  - `--sidecar` and `--no-photos-metadata` adjust how metadata is completed.
- **What to export:** `--include-videos`, `--include-live-videos`, `--include-hidden`,
  `--include-shared` and `--include-smart-albums`.
- **Resuming and retries:** an interrupted export resumes where it stopped. Failed files are retried
  (`--retries`, 0–256, default 16), and stalled iCloud downloads are detected (`--stall-timeout`).
- **Progress:** a progress bar with download speed and ETA, and parallel downloads (`--jobs`).
- **Dry run:** `--dry-run` shows the album tree, the numbers, the disk space needed and how much must
  be downloaded from iCloud.
- **Log file:** `.photos-export/export.log` records errors, warnings, messages from macOS and the
  statistics of each run.
- **Other:** `--version`, and the Mac is prevented from sleeping while an export runs.
