# Changelog

## Unreleased

### 2.4.2
- The app's privacy manifest now lists every system API it uses, for the app and its extensions.
- A gem button at the top of the main screen opens the plans; once you own one it becomes a quiet outline. The plans screen no longer waits forever when the App Store is slow.
- A new plans screen: each paid feature shown as a picture, with the price, renewal terms, Restore and the legal links always in view. It offers Sami monthly, yearly or once, then Miller Suite and Ultimate, and never sells something you already have.
- The plans are now offered once after the first run that saved space (it used to take five runs on three days). Later offers are unchanged.
- A purchase of Miller Suite or Ultimate in another Miller app is now picked up reliably, on every platform.
- The "Miller Suite" lock on a tool card sits under its text, so it no longer breaks letter by letter on a narrow card.
- "No Tasks" and its explanation can be read in light appearance (they were black on the dark background).

### Fixed
- People who bought Sami before it became free could still meet the paywall. A purchase made on iPhone now counts on the Mac and the reverse, and TestFlight no longer forgets that you had Sami before.

### Added
- The plans show themselves, rarely: someone who has finished five runs that saved space on three different days and has bought nothing sees Sami's plans once, after closing a result. Three times in all, weeks apart, never next to a review request, never to anyone who paid. Settings, then Miller Suite, still opens them any time.
- Free tier: Sami now optimizes up to 10 different photos or videos a month for free (the Settings, Miller Suite section shows "N of 10 free items left this month", and nothing is shown to anyone who is unlocked or grandfathered). An item counts once, when its optimize job actually starts; optimizing it again the same month is free. A batch that is bigger than what is left runs as far as it fits, then reports how many were skipped for the limit and shows the options. Shortcuts' Optimize Media follows the same rule with a clear message. Watched folders, schedules and background runs, and the Frames, Extract and audio Convert tools join the unlock. Sami's own monthly and yearly plans unlock everything like the one-time purchase. Unit tests added.

### Changed
- QA: the Settings UI tests keep the control they tap out from under iOS 27's floating navigation bar, so the TMDb key test saves and removes its key again. No change to the app.
- Accent colours: the Edit Tags and Live Photos tool tints, the paused badge, the AV1 caption and the tag editor banner no longer use yellow or orange.

## v2.3.4

### Security
- Restoring from a backup: a manifest (`.sami.json`) on the backup destination that names a
  file or preview outside its own folder (`../`, an absolute path, a path separator) is now
  skipped, so a tampered or shared backup folder cannot make a restore read some other file
  and add it to Photos. Regression tests added.
- The Sami Delete Helper connection now requires the helper's own code signature (its bundle ID
  signed by this Team ID), so another process that registers the same Mach name cannot stand in
  for it.
- The TMDb API key and folder bookmarks are now kept in the Keychain "this device only", out of
  backups that restore onto another device. An existing key is converted the first time it is read.
- Flash player: messages from the page are accepted from its main frame only.
- Share Extension hand-off: a batch manifest naming `.`, an empty name or a symlink is now
  ignored, so a planted link in the shared container cannot make Sami copy a file from
  elsewhere. Regression test added.
- Delete Helper: its log file is now created owner-only (0600).
- Repo hygiene: Xcode user-state files and local agent settings are no longer tracked, and
  `.gitignore` covers keys, certificates and env files. See SECURITY-AUDIT.md.

## v2.3.3

### Fixed
- **Edit Tags keeps TMDB and IMDb IDs in MP4 and M4A files.** The IDs were saved for MP3 but
  lost when an MP4 or M4A was written. Lathe 1.4.4 stores them in the file, and Sami now
  requires that version.

## v2.3.2

### Fixed
- **Folder tasks no longer replace a video with a copy that has lost something.** The
  encoders keep one video track and one audio track, and H.264 and HEVC write stereo. A
  video that was only "smaller" replaced its original even if that came from dropping extra
  audio tracks, surround sound, subtitles or chapters. Such videos (and 3D video) are now
  left alone before any encoding, and the run says why. Every finished encode must also run
  as long as the original and decode before it replaces it. Where a device cannot decode
  AV1, only the tracks and length of an AV1 result are checked. Library tasks that don't
  back up apply the same checks; tasks with a verified backup still compress these videos,
  and the backup keeps the original. HDR is not covered by these checks.
- **A read error partway through an H.264 or HEVC encode now fails the encode** instead of
  being able to finish a cut-off file.
- **Replaced videos have names that match their contents.** MP4, M4V and MOV files keep
  their container where the codec allows it. Others are renamed (for example `.avi` to
  `.mov`).
- **A folder task no longer overwrites a different file when the new name is taken,** for
  example `IMG.jpg` becoming `IMG.heic` beside an existing `IMG.heic`.
- **Choosing a TV show in Edit Tags keeps the season and episode** and looks up that
  episode. Fields a match doesn't have, such as creators, are no longer blanked.
- **Saving a match now includes its release date and database IDs.** IDs are stored in MP3
  files only; the tag library doesn't yet write them to MP4-family files.
- **Settings › About shows the TMDB logo and notice** its API terms require.
- **Compressing a photo keeps its HDR.** An HDR photo carries a gain map, a second small
  image that brightens it on an HDR display. Every still came out without it, whatever
  Preserve HDR said. With the setting on (the default), the Apple and ISO gain maps now go
  with the photo into HEIF, JPEG and AVIF, turned with the picture when AVIF output has to
  be rotated upright or cropped to even dimensions. This covers Quick Optimization, library
  and folder tasks, Shortcuts, previews and an edited RAW's rendering. With the setting off,
  the maps are left out. Files that keep a map are somewhat larger.
- **Re-pairing a Live Photo keeps the still's gain map.**
- WebP output is still SDR: Sami's WebP encoder writes a single picture.
- Turning off "Keep 10-bit color from RAW" in Quick Optimization applies to RAW only; the
  other photos in the run keep their HDR.

## v2.3.1

2.3.0 was replaced by this version while waiting for review, so everything below under
v2.3.0 ships in 2.3.1.

### Fixed
- **Library tasks, folder tasks and Shortcuts develop RAW from a file too,** like Quick
  Optimization since 2.3.0. On a 32 MP CR3, peak memory went from about 2.5 GB to about
  0.9 GB (measured on a Mac), with the same size, color, camera data and quality. Previews
  and background runs use the same path; background runs still render on the CPU.
- With Preserve HDR off, these routes now write 8-bit HEIF from a RAW, as Quick
  Optimization does. Before, the setting was not read.

## v2.3.0

### Added
- **A share extension on iPhone and iPad.** Photos, camera RAW files, video, audio and PDFs
  can be sent to Sami from the share sheet of any app. The extension only takes the files in
  (an App Group inbox) and opens Sami, which does the work: developing a RAW needs far more
  memory than iOS gives an extension. If the app can't be opened from the sheet, the files
  wait and Sami picks them up the next time it comes forward.
- **Quick Optimization chooses where results go:** Save to Photos, Save to Files (Save to
  Folder on the Mac) or Share. It also has a Format picker, and a 10-bit switch for RAW.

### Fixed
- **A camera RAW handed to Quick Optimization is compressed.** It was accepted and listed,
  then dropped without a word, because the Optimize loop matched only JPEG, PNG, HEIF and
  WebP. TIFF, BMP, GIF and AVIF went the same way. Every file now ends as a smaller file,
  "already optimized", or an error that says why.
- **Results whose file type changed can be saved.** The results list kept the input's name,
  which no longer existed (a JPEG that became HEIF, for one). Two inputs that wanted the
  same output name no longer overwrite each other.
- **Quick Optimization develops RAW from the file,** which took peak memory for a 32 MP CR3
  from about 2.4 GB to about 0.7 GB (measured on a Mac).
- **Saving to a folder on the Mac no longer deletes a file of the same name** already there.
- Videos over 2 GB are no longer left out of a quick task, and files still in iCloud are
  downloaded when opened.

## v2.2.3

### Fixed
- **Backing a photo up again no longer sits on "Verifying" for fifteen minutes.** A backup is
  written under a hidden partial name and renamed once it has been read back, and Enter
  Space records the upload under the first name. Backing up a photo that an earlier run had
  already backed up left that run's entry under the final name; Sami found it first, read it
  as older than the new file, and never looked at the new upload's own entry. Whichever of
  the two entries is newer now decides.

## v2.2.2

### Fixed
- **Optimizing a library with Live Photos no longer freezes at "Encoding".** Re-pairing a
  compressed Live Photo wrote every video sample before any audio, and the writer, which
  interleaves the two, stopped accepting video until audio arrived: the app spun on a full
  buffer at 100%+ CPU with the bar stuck. The tracks are now fed together.
- **Cancelling a task and running it again no longer flashes between the old progress and
  "Scanning".** Cancel left the item in flight to finish, and its progress ticks and final
  status kept landing on the task's card beside the new run's own, which also let the
  cancelled run carry on to its next item alongside the new one. Each run now holds a
  generation; a cancelled or superseded run is ignored by the card and stops at its next check.

## v2.2.1

### Added
- **Backups are evicted from the local replica once confirmed.** A backup into a cloud
  folder is meant to move the original off this device. Once every file of an asset —
  originals, thumbnail, manifest — is confirmed stored, Sami asks the system to drop the
  local copies and leave placeholders. Best effort: iCloud Drive everywhere, and on a Mac
  any File Provider location; on iOS a third-party provider's files stay as they are.
- **Edit Tags takes folders (Mac).** Choose a folder in the open panel, or drop one, and
  Sami lists the videos, songs, images and PDFs inside it at any depth, in name order,
  skipping hidden files and anything it can't tag. The Mac's Add Files panel is now
  AppKit's own, which is what lets it offer folders; on iOS the picker is files only. Selecting hundreds of films one by one asked the
  system for a separate access grant per file, and on a mounted remote volume one of those
  timing out failed the whole selection before a single file reached the editor; a folder
  is one grant and one listing.
- **Copy Tags and Paste Tags.** Select one well-tagged file in the Tag Editor and copy its
  tags, then select the others and paste: the cover, genre, creators, kind, show name and
  summaries come across, and each file's own title, season and episode are left alone. The
  copy is taken from the form, so a file just edited into shape can be the baseline before
  it is written. Both are in a card's context menu, and on the Mac in the toolbar too. Copy From File…
  stays for a source that is not in the list.
- **Rename files to their titles.** An option in the Write Tags sheet, off by default: after
  a successful write, a film is renamed “Title.ext” and an episode “Series - S01E02 -
  Title.ext”, so a season still groups on the next load. Characters a file name can't hold
  are replaced, a name that already matches is left alone, and a name another file already
  has is never taken; the report says what was renamed and what was not.
- **Write progress per file.** A tag write rewrites the whole file and copies it back, which
  on a mounted volume is minutes for a film; the progress bar now shows “Rewriting X — 64%”
  and “Copying X back — 30%” and the card shows a ring while saving.
- **Tag reads retry after a timeout.** A file on a mounted remote volume can answer a
  read only once its bytes arrive, and the mount gives up on a read that waits too long
  while the download carries on behind it. The first read of a large film's header is
  exactly that read. Sami now tries a timed-out read again, twice, a few seconds apart,
  instead of reporting "Operation timed out" for a film that would have opened on the
  second try. Other failures are reported at once, as before.

### Fixed
- **Every TMDb candidate shows its poster,** loaded as its row appears; the list used to
  stop at ten.
- **A tag change no longer rewrites the film.** Tags on an MP4, M4V, MOV or M4A are now
  written into the file where it is: Lathe rewrites the `moov` atom alone, crash-safe at
  every step, and the picture and sound never move. A title or cover change on a film on
  a mounted volume took eight minutes — the whole file read in small jumps and copied
  back — and now takes seconds, writing a few megabytes. The file keeps its identity, so
  nothing is staged and nothing copied back, and a single-file grant is enough. A file
  Lathe will not edit in place — fragmented, or carrying user data it cannot take apart —
  and a save that changes the chapter list are rewritten the way they were before. The
  progress text says "Writing tags into…" for the short path.
- **Write Tags writes only the files that changed.** A whole folder selected and Write
  pressed queued every file, and each write is a full rewrite of the film — on a mounted
  remote volume, minutes a file — so an unchanged film cost as much as a changed one for
  nothing. Files without changes are now left alone and counted in the report. Conversion
  still takes every file, since it produces a new one either way. A Cancel button on the
  progress bar stops a batch write, or a folder load, after the file in flight.
- **The Quick Task's mode selector no longer runs off the sheet.** With every mode on
  offer — seven of them, with translated labels — the segmented control was wider than the
  sheet. On the Mac, past four modes it is now a row of buttons that wraps onto a second line; on iPhone and iPad it stays a segmented control.
- **Tags can be written to a file on a mounted volume.** Saving to a film on the Enter
  Space volume failed with "couldn't be saved in the folder": the rewritten file is staged
  on the internal disk, and the system's replace refuses to move it across volumes. Sami
  now copies the rewrite in beside the original under a hidden name and renames it over
  the original in one step; a failure before that leaves the original untouched.
- **Edit Tags no longer beachballs with a library loaded.** Each card decoded its film's
  full cover art from the file's bytes on the main thread, on every update of the grid —
  and an embedded cover can be ten megabytes. With a couple of hundred films loading, the
  interface spent most of its time decoding covers it had already decoded. Covers are now
  decoded once per change, off the main thread, at thumbnail size.
- **A film with a show-name atom is still a film.** Some muxers write a film's title into
  the show-name field, and every such film appeared as a series of one episode. A show
  name now groups a file as an episode only with a season number, an episode number or the
  TV Show kind beside it.
- **Backups to an Enter Space folder no longer sit on "Verifying".** Two causes. Sami
  writes each backup under a hidden partial name and renames it once it has been read
  back; Enter Space's File Provider records the upload under whichever name it first saw,
  so the ledger is now checked under both. And on a Mac a third-party File Provider's
  files report themselves as ubiquitous items, so Sami asked the system's own upload flags
  and never the ledger; every check that can observe a file is now asked, a confirmation
  from any of them counts, and a failure from any of them (a ledger checksum mismatch,
  say) wins. What each check saw is written to the unified log under the
  `UploadConfirmation` category, once per change, so a wait can be read rather than
  guessed at.
- **Pause pauses.** Pressing Pause marked the task paused, and the very next progress
  tick marked it running again, so a run never stopped. Pause now holds the run at the
  next item boundary — the file or photo in flight finishes first, shown as "Pausing…",
  because an encode or a backup can't be left half done — and Resume carries on from
  there instead of starting the task over. Cancel still works while paused. The menu
  bar item's Pause and Resume do the same.

## v2.2.0

### Added
- **Backups are confirmed before an original is queued for deletion.** Sami now waits
  until the destination confirms it holds the backup, not just until the local write
  finished. For iCloud Drive it reads the upload status; for an Enter Space remote it
  reads the upload ledger the Enter Space File Provider writes. For any other Files-app
  location whose uploads Sami cannot observe, iOS stops and leaves the original alone
  unless you choose to trust that location in the task editor. A failed or timed-out
  upload removes the unconfirmed copy and queues nothing.
- **Restoring from a backup downloads cloud-only files first.**
- **Flash thumbnails.** Drop one or many `.swf` files on the main window (or on the Flash
  Player) and Sami offers to cut a still thumbnail from each with Ruffle, as WebP, AVIF,
  JPEG, PNG or HEIC. Pick how far into each movie to look (a blank first frame is skipped
  automatically), the size, and whether to keep transparency. A movie that can't be played
  is reported on its own without stopping the rest. The exporter is Lathe's new
  `SWFThumbnailer`. Needs Lathe 1.3.0.
- **Skip plain frames.** Both Flash thumbnails and video cover art can now skip frames that are
  mostly one color (a black fade, a title card, an empty stage). Flash thumbnails keep looking
  for up to 5, 10 or 30 seconds past the chosen point. Video covers try the middle first, then
  move outward.
- **Automatic cover art for videos with no match.** Auto-tagging a video that TMDb can't match
  (or matches without a poster) now uses the best frame from the video itself.
- **Drop one Flash movie, get a choice.** A single dropped `.swf` asks whether to play and
  record it in the Flash Player or make a thumbnail.
- **Sami Delete Helper (Mac, optional).** A separate, notarized helper app that confirms
  macOS's "Allow Sami to delete…" prompt when you delete originals from the Deletion
  Queue, so a batch no longer waits for a click. It answers only the prompt for a deletion
  Sami has just asked for, and leaves anything it doesn't recognise for you. Off by
  default: Settings → Photos Deletion appears once the helper is installed.

## v2.1.1

### Added
- **Optimized for iPhone Duo.** iPhone Duo App Store screenshots in all nine listing
  languages.

### Fixed
- **Saving an edit to a task keeps its description and preview setting.**
- **Run History** opens with the task's runs and reads them safely, and a task keeps its
  last run's summary across a relaunch. On the Mac it and its detail open at a size that
  shows the runs.
- **A re-encoded video keeps the date and place it was recorded.**
- **Folder tasks scan with the task's own minimum file size.**
- **Album picker:** says there are no albums instead of loading for ever.
- **Tag editor:** Paste Chapters opens its sheet instead of closing the editor.
- **Quick task summary:** a long file list scrolls instead of hiding Done.
- **Settings** saved by an older version are kept, and the CPU usage choices and section
  summaries are translated.
- Unused views and code removed; UI test suites for iPhone, iPad and Mac added.

## v2.1.0

### Added
- **Browse Backups.** A new screen (in the menu, and in the Deletion Queue) shows any
  backup destination as a grid of pictures, grouped by month. You can search it, filter
  it to Live Photos, videos or RAW, play a Live Photo's motion, and put any original back
  in Photos with its date, place, favourite and albums. Checksums are checked on the way
  back in, so a backup that has changed since it was written is refused. If the original
  is still in the Deletion Queue, Sami offers to keep it instead of copying it back, and
  can delete the compressed copy at the same time.
- **Live Photos in Photos tasks.** A task can now leave Live Photos alone (the default),
  compress both halves and keep the result a Live Photo, or keep only the still (this
  needs a backup, so the motion isn't lost). The new pair keeps the original's identifier
  and the moment the still was taken, and the system checks it is a real Live Photo
  before it goes into the library.
- **Delete Originals After Backup**, per task. Nothing in iCloud gets smaller until the
  replaced originals are deleted. With this on, the originals whose backup was verified
  are deleted at the end of the run, behind one system prompt for the whole run. A run
  that finishes with Sami closed sends a notification instead, and tapping it opens the
  Deletion Queue.
- **Schedules run.** The task editor's Daily / Weekly / Monthly schedule used to be saved
  and never acted on. Scheduled tasks now run whenever Sami is running, including on a
  Mac with only the menu bar item open. On iPhone and iPad they can also run with Sami
  closed (Settings › Background Processing), usually overnight while charging. Photos
  are done in the background. Videos and Live Photos wait until Sami is next open,
  because iOS stops video encoding in the background. A destination that's offline is
  retried hourly at most.

### Fixed
- **Watched folders no longer close files that aren't theirs.** Stopping a folder watch
  closed each of its file handles twice; the second close could land on whatever file Sami
  had just opened, so a save or optimization started right after a watch stopped could
  fail. Each handle is now closed exactly once.
- **A Photos task that backs up no longer replaces anything without a backup.** Before,
  if the backup failed, or the backup folder couldn't be found, the photo was replaced
  anyway. Now an unreachable or full destination stops the run before anything changes,
  and any failed copy leaves that original as it was. The same applies to folder tasks.
- **Backups are verified.** Each file is flushed to disk, read back past the cache, and
  checked against a SHA-256 of the original. Only then does it get its real name, and
  only then is the original replaced.
- **The backup is the original.** Photos backups were the edited, rendered image: a RAW
  came out as its JPEG, and a Live Photo's video was missing. They are now every stored
  file as shot: the photo, the RAW of a RAW+JPEG pair, the Live Photo video, and the
  edited version and its edits when there are any. Each asset gets a `.sami.json`
  manifest with its date, place, favourite, hidden state, albums, iCloud identifier,
  checksums, and the identifier of the compressed copy that replaced it. A small
  `.sami.jpg` preview sits beside them.
- **The compressed copy stays in the original's albums,** and keeps its hidden state as
  well as its date, place and favourite.
- **A compressed copy is never compressed again.** Its identifier wasn't recorded, so the
  next run could pick up a replaced video and shrink it a second time.
- **The Deletion Queue's Restore did the wrong thing.** It replaced the original with its
  own backup. It is now **Keep Originals**, which takes the original out of the queue and
  deletes the compressed copy. Originals with a verified backup carry a badge, and one
  button deletes all of them.
- **A Photos task's favourites and album filters were ignored.** The library scan used
  hidden global defaults, which skipped every favourite and every photo in an album,
  and anything under 5 MB (50 MB for videos), whatever the task said. A task set to
  "All" found nothing in a library of favourites. The scan now uses the task's own
  filters. Smart albums like "Videos" and "Live Photos" no longer count as albums.
- **Deletion Queue thumbnails.** A photo added moments earlier, such as a compressed
  copy or a restored original, stayed a grey placeholder because only cached thumbnails
  were asked for.
- **Task editor on iPhone.** The bottom bar broke "Cancel" and "Back" mid-word with four
  buttons on screen. It now keeps every button on one line and shortens "Save with
  Defaults" to "Save" where it doesn't fit. The Schedule and Live Photos menus had no
  label, and Daily / Weekly / Monthly were shown in English in every language.
- **Background optimization never ran.** It was never scheduled. When it did run, it
  ignored tasks and backups entirely. It has been replaced by the scheduled-task runner
  above.

### Under the hood
- Task execution moved out of the task list view into `TaskExecutor`, so a run no longer
  needs a window open.
- Soren gates the release on a new `photos-archive` suite, which provisions a simulator
  with Photos access and fails if those tests are skipped. `photos-archive-nas` runs the
  same tests with every backup written to a NAS over SMB.
- New tests run the whole pipeline against a real simulator photo library: an
  unreachable destination changes nothing, checksums match, metadata and albums carry
  over, a Live Photo stays live, and a restore is byte-for-byte the original.
- Lathe 1.2.1 (from 1.2.0), and the project now requires at least 1.2.1. Its AV1
  encoder library is rebuilt so that linking it no longer warns that one of its objects
  was built for macOS 27; the encoder itself is unchanged.

## v2.0.4

### Fixed
- **AVIF opens everywhere.** An AVIF Sami wrote from an odd-sized picture opened only on
  Apple devices: Chrome and Firefox showed it a pixel too large, or refused it outright.
  AVIF now goes through Lathe's encoder, which writes even dimensions by cropping the
  last column or row (a rotated photo is turned upright first) and keeps the metadata.
- **The shared download folder keeps one name.** On the Mac, a folder chosen for the
  Lathe downloader was announced as the open panel spelled it, then as its real path
  after the next launch (`/private/var` for `/var`, a symlink's target for the link).
  It is now announced as its real path from the moment it is chosen, so the downloader
  is given the same path every launch.

### Under the hood
- Lathe 1.2.0 (from 1.1.0), and the project now requires at least 1.2.0.
- The TMDb key's keychain constants and cache are no longer tied to the main actor,
  which they were reached from outside of (eight concurrency warnings).
- The rest of the build's concurrency warnings: Live Photo metadata keys, video
  progress reporting, and optimization settings (a plain value, no longer tied to the
  main actor), plus the test fixtures that write sample media.

## v2.0.3

### Fixed
- **More of the app is translated.** Age filters ("1 Month"), the space saved on a
  finished task, the Films group in the tag editor, the TMDb-key and statistics
  summaries in Settings, and the comparison's "Optimizing a copy…" / "Couldn't build a
  preview" were drawn in English in every language.
- The video summary in Settings read "HDR: )On" — a stray bracket inside the text.
- **Folder tasks show their pictures.** The preview of a folder task drew a generic
  icon for every file; photos now show a thumbnail read from the file.
- **Readable in Light mode.** The task list's title and section headings, and the whole
  task preview, were dark text on the dark ocean background.

### Store
- New App Store screenshots for iPhone, iPad and Mac in all nine languages, captured
  with the app running in each language over sample media named in that language.
  The capture rigs build that media per locale (`Tools/screenshot_media.py`), use
  their own simulators, and the Mac rig captures every locale.
- Apple's **Files** and **Shortcuts** apps are now called by their local names in
  every translation (文件 / Dateien / Fichiers…, 快捷指令 / Kurzbefehle /
  Raccourcis…). The translation tool had treated both as untranslatable brand
  names, but Apple ships them translated, so strings like "从 Files 打开" didn't
  match what people see on their home screen.

## v2.0.0 — Unreleased

Sami becomes a media toolbox: the optimizer it was, plus conversion, tags, Live
Photos and Flash movies, on a new engine.

### Added
- **Tools on the main screen.** Convert & Combine, Edit Tags, Live Photos and Flash
  Movies each get a card, in one row on a wide window and two by two on a narrow one.
- **Convert & Combine.** Drop files or folders and turn them into another format —
  images, video, audio, animations, PDFs and comic archives — or combine a folder of
  images into one animation, PDF or book.
- **Visually lossless.** A checkbox beside each quality slider — images and video —
  that lets Sami choose the quality per file: the smallest result that still looks
  the same as the original, measured against it rather than guessed. Photos are
  tried at several qualities; videos at several bitrates on a few short clips, then
  encoded once. When nothing smaller looks the same, the original is kept.
- **More formats.** WebP (still and animated) and AVIF images; AV1 video, encoded on
  the device, with a progress bar and a clear note while a long encode runs; MP3
  audio.
- **Tag editor.** Titles, artists, artwork, TV and film details, chapters and
  subtitles for video and music files, with online lookup using your own TMDb and
  OpenSubtitles keys. On the Mac it fills its window, with details in an inspector.
- **Live Photos.** Take a Live Photo apart, combine a photo and a video into one,
  turn a video into a Live Photo, or turn one into an animation — each on its own tab.
- **Flash movies.** Open a `.swf`, play it with its sound, and record it at up to 4K
  at a high frame rate — even with the speakers muted — then save it or convert it.
  The pictures and sounds a movie stores can also be extracted as files.

### Changed
- **The media engine is Lathe 1.0**, the open-source library Sami is built on.
- **Optimizing shows its work.** The current step, the file and any note sit on their
  own lines, and a run ends by saying what was skipped and why, and what failed.
- **Statistics sync through iCloud per device**, count each file under the right
  type, and survive a reset on another device.

- **Every screen is translated.** The new tools, and a number of older labels,
  settings summaries and messages that reached the screen in English, are now in all
  nine languages.

### Fixed
- Saving tags to an MP4 no longer deletes its chapters.
- Background optimization no longer rewrites a photo or video in the library when
  the result is not smaller.
- File work no longer runs on the main thread, so large batches stay responsive.

## Earlier unreleased fixes

### Fixed
- **The folder-permission and settings text is no longer English-only.** Ten strings
  reached the screen without ever reaching the catalog, so every language saw the
  English: the four Settings section headers, and the whole folder-access path —
  the macOS panel that asks for a folder, and the "some folders were skipped"
  warning that explains a short scan. That warning matters most in the languages
  that could not read it. All ten are translated into the Big 8 now.
- **Siri understands Sami's shortcuts in eight more languages.** The App Shortcut
  phrases ("Run Sami task", "Shrink files with Sami") had no `AppShortcuts.xcstrings`
  at all, so the only way to invoke them by voice was in English. All five phrases
  are translated, each keeping the app-name token Siri substitutes.
- Four `#Preview` strings are no longer marked for translation. They exist only
  inside Xcode previews and never ship, but they were being harvested as
  translatable work.

## v1.4.3 — 2026-09-07

A localization fix: the scan counter was broken in Japanese and Korean, and printed an English noun everywhere else.

### Fixed
- **The scan counter no longer reads its own count as text in Japanese and Korean.**
  "%lld matching %@ found" was given a number and then an English noun — "files"
  or "assets" — chosen in code. Two problems came out of that. Every language
  printed the English noun, because a value passed in is a value, not something
  a translator ever sees; German read "%lld passende files gefunden". And
  Japanese and Korean, which put the noun before the count, had to move the two
  placeholders — but unnumbered placeholders are filled in the order they appear,
  so moving them handed the count to the slot expecting text. That line
  dereferenced an integer as an object every time a scan ran in either language.
  The sentence is now written once for files and once for assets, each taking
  only the number, and translated into all eight languages — so the noun is
  finally translated too, and there is no second placeholder left to misorder.
  The header count beside it ("%lld files" / "%lld assets") had the same English
  noun passed in and is fixed the same way.

## v1.4.2 (build 55) — 2026-09-01

Maintenance release: refreshed, fully localized App Store screenshots across all eight additional languages, and small under-the-hood refinements.

### Changed
- **The Mac build is now Apple-silicon-only.** The Intel (x86_64) slice is gone, as Apple's
  September 2026 Mac App Store notice allows for apps that require macOS 13 or later (Sami requires
  macOS 26, and macOS 27 runs only on Apple silicon). Nothing changes for the iPhone, iPad, or Watch
  builds.

## v1.4.1 (build 42)

Addresses the macOS App Review rejection of 1.4.0. Choosing the **Home folder** made Sami's scan
recurse straight into `~/Desktop`, `~/Documents`, and the Apple Music library — each of which is
protected by a privacy layer that a user-selected folder grant does **not** satisfy — so macOS threw
up three unexplained permission dialogs in a row. The app had no purpose strings, so there was
nothing for the system to say on its behalf.

### Fixed
- **Permission prompts now explain themselves.** Added `NSDesktopFolderUsageDescription`,
  `NSDocumentsFolderUsageDescription`, `NSDownloadsFolderUsageDescription`,
  `NSRemovableVolumesUsageDescription`, and `NSNetworkVolumesUsageDescription`. These grant nothing
  and widen nothing — a folder is still only read after you pick it, and macOS still asks first.
  They exist so the dialog says *why* instead of showing generic system text.
- **Declining a folder no longer truncates the scan.** The directory enumerator had no
  `errorHandler`, so the first "Don't Allow" ended the entire walk and the scan came back short with
  no indication why. A refusal now drops that one subtree and the rest of the scan continues.

### Added
- **Declining a folder is now recoverable, and visible.** A refused folder used to be
  indistinguishable from an empty one — and because macOS remembers the answer, it stayed missing
  from every later scan with nothing to explain it. Scans now report which folders were refused, and
  each offers **Allow…**. That opens the folder picker already pointed at the folder in question:
  choosing it there *is* the consent, so access is granted with no second system dialog and no trip
  into System Settings to hunt for a checkbox. So if you want Sami working on Desktop or Documents
  after all, it takes one click. Only genuine refusals offer this — a disconnected drive or a
  vanished file is not mistaken for a permission problem.

### Changed
- **Managed libraries are never scanned** — `.photoslibrary`, `.musiclibrary`, `.tvlibrary`,
  `.fcpbundle` and friends, plus `~/Music/Music`, `~/Music/iTunes`, `~/Library` and the Trash. This
  is a correctness rule rather than a permissions one: rewriting a file inside a managed library to
  save space corrupts the database that owns it, and no permission grant makes that safe. Pointing
  Sami *directly* at one is still honoured as a deliberate instruction. Loose files elsewhere under
  `~/Music` are unaffected.
- **The scan no longer descends into package internals** (`.skipsPackageDescendants`), so an `.app`
  or a library bundle is treated as one opaque item rather than a folder of media.

`~/Desktop`, `~/Documents`, and `~/Downloads` are still scanned — they are legitimate places to keep
media worth optimizing. macOS asks, and Sami honours the answer either way.

## v1.4.0 (build 40)

The support surface in Settings was decorative. Two rows rendered a chevron and swallowed every tap, and About had the wrong version typed into it.

### Fixed
- **"Feedback & Support" and "Enjoying Sami?" now open.** Both `CollapsibleSection`s were constructed with `isExpanded: .constant(false)` — a binding whose setter discards the write — so `isExpanded.toggle()` in the header button was a no-op and the body was never rendered. The rows looked interactive (chevron, summary, hit-testable header) and did nothing, which is the worst version of this bug: the user can't tell it's broken, only that the app is. They're `MillerKit.SupportDisclosure` rows now, which own their own sheet and therefore can't depend on a host expander working at all.
- **About shows the real version.** The row and its summary both had `"1.0.0"` typed in as a literal, so a 1.3.0 build claimed 1.0.0. Now `MillerKit.AppVersion`, read from the app bundle. About also uses `MillerKit.AboutRows`, which replaces the "Documentation" link that pointed at bare `https://github.com` with the privacy policy and Sami's own page.
- **The collapsible section headers are localizable.** `CollapsibleSection.title` was a `String`; `Text(someString)` bypasses the string catalog entirely, so every section header on this screen rendered in English in all eight localizations. It's a `LocalizedStringKey` now (every call site already passed a literal).

### Changed
- MillerKit 1.1.0. The `SupportDisclosure` / `AboutRows` / `AppVersion` APIs used above are new in it, and its catalog covers all eight languages, so the support and About wording is translated rather than English-only.

## v1.2.2 (build 38)

Stability and reliability release. No behavior changes — the same shipping app, rebuilt with warnings-as-errors enforced so the toolchain catches concurrency and lifetime issues at compile time.

### Fixed
- **Clean warnings-as-errors build (the fix that wasn't yet in the live binary).** The `SWIFT_TREAT_WARNINGS_AS_ERRORS` work landed on `main` (commit `e156f33`) but never shipped: build 37 was cut before it. Build 38 carries it — `ContinuedProcessingService`'s keepalive task captures `[weak self]` and the progress nudge clamps in whole progress units, and `OutputDelivery`'s policy is `nonisolated` — so the release binary is the warning-clean one.

### Developer
- `ResumeCheckpoint`'s `Equatable` conformance is now declared on a `nonisolated extension`. Under the app target's `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, the synthesized `==` was main-actor-isolated and the (nonisolated) test target couldn't compare two checkpoints — a Swift 6 error that broke the SamiTests coverage gate. The conformance is now usable from any isolation. No production behavior change; the type's `let`-only fields keep it `Sendable`. SamiTests green; app-logic coverage 54.79%.

## v1.2.1 (build 37)

Device-QA round 3 of the `BGContinuedProcessingTask` Optimize Media path. Build 36's background encode still died on a real device: backgrounding mid-encode showed "operation interrupted" and the job got stuck, and the foregrounded app didn't show the encode's progress until the user manually tapped Run. Both are fixed by adopting Pano Owl's now-working background-processing pattern.

### Fixed
- **Background encode now survives backgrounding (no more "operation interrupted").** The continued-processing task had no progress keepalive, so a long single-file encode that legitimately went quiet between percent ticks looked stalled and `dasd` force-expired it — surfacing as AVFoundation's "operation interrupted" the moment the app was backgrounded or the phone locked. Following Pano Owl's lesson, the runner now bumps `progress` one unit every 20 s (well inside dasd's ~30 s stall window, clamped below the current file's boundary so it never overtakes the real encoder fraction or reports a file done early), so a quiet encode never looks dead and the system keeps it alive under the progress pill.
- **Expired encodes are now RESUMABLE instead of failing.** If the system genuinely reclaims the task (locking the device does this — nothing in the API prevents it), the job is checkpointed rather than dropped: its staged inputs already survive in Application Support (each original is deleted only after its optimized output is written atomically), so a `.sami-resume.json` manifest of the remaining files is written, the job is marked **resumable**, and the next time Sami foregrounds it **resumes a fresh continued task from where it left off** (Pano-Owl pattern — a foregrounded submission is legal) — finishing the rest instead of dying with "operation interrupted". A queued BGProcessing fallback still covers the work if the user never reopens Sami. Only the unfinished files are resumed; nothing is lost or redone.
- **Foreground shows the live progress row immediately — no manual Run.** When the intent foregrounds Sami, the task list now mirrors the activity board on scene-phase `.active` *right away* (`refreshShortcutJobActivities()`), so the in-progress encode's live progress row appears the instant the app comes forward instead of only after the user taps Run. The same `.active` pass auto-resumes any paused (resumable) job.

### Added
- `ResumableEncodePolicy` (pure, hermetic) — keepalive cadence/ceiling/nudge math, the resume-when-work-remains rule, and the foreground live-progress-row visibility contract; the Sami sibling of Pano Owl's `ContinuedStitchPolicy`.
- `ShortcutJobActivity.State.resumable` — surfaced in the task list ("Paused — resuming…"), Get Job Status ("Paused — resumes when you open Sami"), and never pruned (it's live work).
- `ResumeCheckpoint` — the on-disk resume manifest (`.sami-resume.json`) written into the staging folder on expiration; `ContinuedOptimizationRunner.resumePausedJobs()` reads it back on foreground. DEBUG `-SamiQAResumeProbe` launch hook proves the checkpoint survives expiration and clears on resume in the simulator.

### Developer
- `ContinuedOptimizationRunner` gained an injected `checkpointResumable` seam (expiration now checkpoints instead of silently requeueing) and a keepalive task wired to the encode task's lifetime. SamiTests: 71 → 79 — new `ResumableEncodePolicyTests` (keepalive math, resume rule, live-row visibility), `ResumeCheckpointTests` (manifest round-trip), and the runner's expiration tests rewritten to assert the resumable checkpoint (only remaining files, never a failure/"interrupted"). All hermetic; verified in the iOS simulator (continued processing is denied there — the exact failure that used to be silent).

## v1.2.1 (build 36)

Device-QA round 2 of the build-35 `BGContinuedProcessingTask` integration — three on-device bugs fixed and verified by driving the exact intent code path in the simulator (continued processing is denied there, which is precisely the failure that used to be silent).

### Fixed
- **Optimize Media from Shortcuts no longer chimes-and-dies.** When the system refuses the continued-processing submission — which it always does in the Simulator and on unsupported devices (`BGTaskSchedulerErrorDomain` Code 1), and can on a real device under load / on a registration race — build 35 fell back to the queued path *silently*: the shortcut chimed, foregrounded Sami, and then showed no pill, no progress, and no error. Every failure path now produces a **visible** fallback: the refusal reason is written to `ShortcutJobActivityBoard`, an "Optimization Queued" notification fires (`notifyQueuedFallback`), the intent returns a dialog that says it was queued in Sami, and — because the intent can queue a job while the app is *already* foregrounded (after the foreground hop) — the task list now drains the queue on `.shortcutTaskQueued`, on scene-phase `.active`, and after any in-progress run finishes (not just `onAppear`), so the job actually starts instead of sitting until the next cold open. Decision points across `ContinuedProcessingService`, `OptimizeMediaIntent`, `SamiIntentServices`, and `ShortcutTaskQueue` log to the `com.blainemiller.Sami` / `ShortcutJobs` subsystem for tracing.
- **Stale intent job rows.** Completed/failed one-off Optimize Media jobs used to live in the main task list forever as dead, never-runnable rows. They now move to a **"Shortcut History"** section (with a **Clear** control and per-row Remove) and auto-prune on the next foreground once the user has had time to see the result — completed after 1 h, failed after 24 h (the reason stays visible until then). `ShortcutJobPruner` is a pure decision function; it never touches user-created tasks, queued jobs, or anything running.
- **Phantom output (completed optimizations were invisible).** A finished one-off job left its optimized files in the app's hidden Application Support staging folder — nowhere the user could reach them. Outputs are now **delivered** on completion (both the continued-processing runner and the queued in-app run): Photos-sourced media (camera-roll filename / DCIM-or-photo-library source URL, captured into a per-job manifest at intent time) goes **back to the Photos library** via add-only `PHPhotoLibrary` authorization, with a clear note and a Files fallback if access is denied; everything else (share-sheet/Files sources, PDFs) lands in a user-visible **`Documents/Optimized`** folder, now exposed in the Files app and Finder via `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`. The completion notification and the job's detail row say where the files went ("N saved to Photos", "N in Files ▸ Sami ▸ Optimized"), and history rows for Files-delivered jobs get a **Show in Files** button that opens the folder. Name collisions in `Optimized` are de-duplicated (`clip 2.mp4`), and the hidden staging folder is emptied after delivery.

### Added
- `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`, and `NSPhotoLibraryAddUsageDescription` (Info.plist) for output delivery.
- **Launch/foreground housekeeping** (`StagedJobJanitor`): removes staging folders whose job no longer exists and `SamiIntent-*` / `SamiIntentProbe-*` temp dirs stranded by a killed Shortcuts run (grace period so it never races a live intent).

### Developer
- New hermetic types — all pure or seam-injected: `OutputDestinationPolicy` (Photos-vs-Files provenance), `StagedJobManifest` (per-job destinations, matched across optimizer renames), `OutputDeliveryService` (injected Photos adder + documents root), `ShortcutJobPruner`, `StagedJobJanitor`. `ContinuedOptimizationRunner` gained an injected `deliver` seam; `ShortcutOptimizationNotifying` gained `notifyQueuedFallback` and a `destination` on `notifyCompleted`. `SamiQAHooks` (DEBUG) drives `handleLongConversion` from a launch argument so the whole long-conversion path is exercisable in the simulator without Shortcuts. SamiTests: 56 → 71 tests (new `OutputDeliveryAndMaintenanceTests` + expanded `ContinuedProcessingTests`/`AppIntentsTests`), all hermetic.

## v1.2.1 (build 35)

### Changed
- **Optimize Media long conversions now continue in the background (iOS 26 `BGContinuedProcessingTask`).** Build 34 staged a predicted-long encode (>150 s) into a silent queued job that only ran the next time Sami opened. The intent now submits a continued-processing task instead: the system shows its progress pill driven by the **real encoder progress** (AVAssetWriter/SVT-AV1 fraction, 100 units per file, monotonic), the shortcut returns immediately, and a local notification fires when the encode finishes or fails. A backgrounded intent first hops to the foreground (`supportedModes = [.background, .foreground(.dynamic)]` + `continueInForeground`) because continued-processing submissions are made on behalf of the foregrounded app. The request uses the `.fail` strategy and asks for **no GPU resource** (Sami's encodes are media-engine work): if the system declines the submission, the foreground hop is denied, or the platform has no continued processing (macOS), the build-34 queued-job path is used unchanged.

### Added
- `BGTaskSchedulerPermittedIdentifiers` wildcard `com.blainemiller.Sami.continued.*` (Info.plist); every encode runs under a one-shot `com.blainemiller.Sami.continued.<job UUID>` instance identifier (continued tasks register at submit time and an identifier can only ever be registered once).
- **Shortcut job visibility.** New `ShortcutJobActivityBoard` persists queued/running/completed/failed state (+ live progress and detail) for jobs started from Shortcuts. The in-app task list shows a live progress row that mirrors the system pill while a background encode runs, "Runs the next time Sami opens" for queued one-offs, and the failure reason for failed ones; **Get Job Status** now reports "Optimizing — N% (file)" for running background encodes and "Failed — reason" for failed ones (until a newer run supersedes the record). Completed continued runs stamp the job's normal last-run summary.
- Completion/failure local notifications for background optimizations (`NotificationService: ShortcutOptimizationNotifying`; permission is requested when the task is submitted, while the app is foregrounded).
- **Expiration safety:** if the system expires the continued task mid-batch the encode cancels cleanly — outputs are written atomically and originals deleted only after a file fully succeeds — and the remaining files are re-queued on the build-34 queued path, so the work is never lost.

### Fixed
- Stale shortcut-job rows: starting an in-app run for a job now clears its shortcut-activity record, so a drained queued one-off (or a re-run after a background failure) no longer shows an outdated "queued"/"failed" line in the task list.

### Developer
- Everything is testable without BGTaskScheduler: `LongEncodePolicy` (pure decision function), `ContinuedProcessingScheduling`/`ContinuedProcessingTaskHandle` seams (production wraps `BGTaskScheduler`/`BGContinuedProcessingTask`, iOS-only), `ContinuedOptimizationRunner` with injected optimizer/board/notifier/store/requeue, new `SamiIntentServices` hooks (`continuedProcessingSupported`, `startContinuedOptimization`, `jobActivity`), and `OneOffShortcutJobFactory.makeStagedJob`/`discardStagedJob` (staging split from queueing; rejected submissions roll the staged job back). New `ContinuedProcessingTests` suite — 22 tests covering the policy matrix, the activity board (ordering, clamping, bounding, change notifications), the intent's long-conversion dispatch (foreground hop, declined hop, rejected submission, unsupported platform), the runner (success with real-progress mapping, multi-file titles, encoder failure, expiration requeue, rejected submission), and Get Job Status activity reporting. SamiTests: 34 → 56 tests, all hermetic.

## v2.3.4 (build 34)

### Fixed
- **Optimize Media (Shortcuts) no longer times out on videos.** The intent previously only advanced its progress once per *file*, so a multi-minute video encode looked stalled and Shortcuts killed the intent. It now pipes the real encoder progress (AVAssetWriter / SVT-AV1 fraction from `VideoOptimizer`) into the intent's `ProgressReportingIntent` progress — 100 sub-units per file, monotonic, throttled to whole-percent updates — so Shortcuts sees steady forward movement for the entire encode. Images and PDFs still advance one step per file.

### Added
- **Safety valve for very long conversions** (Optimize Media intent): before converting, each video's duration is probed (metadata read) and the encode time predicted — H.264/HEVC ≈ real time on the hardware encoder (conservative), SVT-AV1 ≈ 8× real time. If any file is predicted to take **more than 150 s (2.5 minutes — `SamiIntentServices.longConversionThreshold`; Shortcuts kills foreground app intents around the 3-minute mark)**, nothing is converted inline: the whole batch is staged into the app container, wrapped in a one-off local-folder job (preview off, fully permissive filters, the chosen profile's settings), saved to the job store, and enqueued on the existing Shortcuts task queue (`OneOffShortcutJobFactory`). The intent returns immediately with "Optimizing in Sami — check Job Status for '<job name>'", and the job runs through the normal queued-task path next time the app is active (background processing on iOS). Unreadable/garbage video bytes degrade to a nil prediction and run inline as before.

### Developer
- `OnTheFlyOptimizing` gained two seams: `onProgress` (per-file conversion fraction) and `predictedConversionSeconds` (safety-valve probe); `SamiIntentServices.enqueueLongConversionJob` is the mockable fallback hook. New hermetic tests cover mid-encode progress mapping (including monotonicity under out-of-order callbacks), per-file stepping for images/PDFs, the long-path fallback (whole batch enqueued, nothing converted inline), the exact-threshold boundary (still inline), and nil predictions for non-videos/unreadable bytes.
- Removed leftover Xcode template scaffolding: `Sami/Item.swift` (unused SwiftData `Item` model), `Sami/ContentView.swift` (unused template list view — the app's entry is `SamiApp` → `MainTabView`), and the empty `SamiTests/SamiTests.swift` example test. Dropped their now-dead exclusion patterns from `scripts/coverage-check.sh`.
- **App-logic coverage gate** (`scripts/coverage-check.sh`, wired into `.local-ci.conf` as `PREBUILD_CMD`): runs the hermetic `SamiTests` suite with coverage and fails the release pipeline if app-logic line coverage drops below 50% (ratchet — raise as coverage grows, never lower). App-logic = everything except SwiftUI view bodies, the app shell, Photos/AVFoundation/encoder-bound service internals, and other documented exclusions listed in the script.
- New `CoreLogicTests` suite (5 tests): `MediaTypeFilter` matching, `MediaResourceType` UTI mapping (including the `public.mpeg-4` regression case), `TaskOptimizationConfig` ↔ `OptimizationSettings` mapping, `TaskDefinition` legacy-payload decoding (notification-flag migration, optionless `.localFolder`), and `OptimizationResult`/`OptimizationSummary` math. Gated app-logic coverage: 25.1% → 52.7%.

## 1.2.0 (build 32) — 2026-06-11

### Added
- **Full App Intents / Shortcuts support** (iOS 26 wave):
  - **Create Optimization Job** — creates a Photos Library job with the real model's parameters: media-type filters (photos/videos/PDFs), age window, minimum file size, image quality, video codec/resolution/frame-rate caps, preview requirement, and enabled state. Returns the job entity.
  - **Run Sami Task** (existing) — queues a job for background processing.
  - **List Jobs** — returns all jobs (optionally enabled-only) as entities for chaining.
  - **Get Job Status** — Queued / Disabled / Idle with last-run time / Never run.
  - **Optimize Media** — runs image (JPEG/PNG/GIF/RAW), video, and PDF files straight through Sami's real optimizers with a chosen **Preference Profile** (your global settings or any job's profile) and returns the optimized files. Reports progress.
  - **Get Setting / Set Setting** — curated global settings (image/video quality, auto video quality, codec, max resolution, max frame rate, time window, resource usage, backup toggle). The security-scoped backup folder bookmark is never exposed.
  - App Shortcuts: "Run Sami task" and new "Optimize media with Sami".
  - Jobs and preference profiles are donated to Spotlight (IndexedEntity) at launch and whenever jobs change.

### Fixed
- Two main-actor isolation warnings in `OptimizationSettings.readShowMenuBarExtraAtLaunch()` (would be errors in Swift 6 mode).

### Notes
- Jobs created from Shortcuts always use the Photos Library source; local-folder jobs need a security-scoped folder bookmark that can only be granted through the app's folder picker.

## 1.1.0 (build 10)
- Watched folders, run conditions, resource usage levels, backup service, screenshot automation.
