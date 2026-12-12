# macOS test plan (manual, disposable data only)
- Build both architectures; launch and switch modes.
- Switch saved path tabs; unplug a test NAS and verify errors and no writes to the local mount path.
- Copy into a destination containing a same-name sentinel file; verify sentinel digest unchanged.
- Test rename/move collision and undo using disposable files. Check original and destination contents.
- Check trash confirmation and appearance in both themes.

## B2
Verify that the comparison toolbar and result area are absent, regular list backgrounds remain, and copying with SHA-256 and Cmd+D duplication still work.

## B9: SMB publication and cleanup (disposable files only)
- Use a mounted Synology share and copy one small JPEG; inspect the log for sync, close, exclusive rename or hard-link error codes. Compare source and destination SHA-256 independently.
- Repeat with a pre-existing same-name file containing different data. Verify its digest is unchanged.
- Interrupt a larger Explorer copy; use Aufräumen before Verwerfen. Confirm only current-job temporary files disappear, completed files and folders remain, and the checkpoint can still be resumed.
- Disconnect the test NAS before cleanup; no deletion on the local mount path is permitted. Reconnect the original share before retrying.
- Verify both local and SMB volumes in the Laufwerke menu; verify the menu opens the actual mount path even when macOS added a numeric suffix.
- If the server does not support either exclusive rename or exclusive hard links, expect a safe failure, not overwrite.

## B11 (disposable files only)
- Create a fresh B11 Explorer job to an empty test directory; interrupt during SMB direct publication. Resume must verify a complete visible file or report an incomplete one; never silently skip mismatched content.
- Choose Aufräumen > Teilkopien entfernen. Compare hashes of completed copies and original files; verify that owned incomplete files and empty owned directories disappear when identity is available. Resume and compare all files with the source.
- Repeat with a fresh job, include an existing sentinel file and existing folder; interrupt after several completed files. Choose Auftrag rückgängig machen. Check that journaled unchanged new files disappear, existing files and folders remain, and newly created empty directories disappear.
- Modify or replace a completed target before rollback. It must remain and be reported. Repeat with an extra unrelated file in a new directory; that directory must remain.
- Disconnect NAS before cleanup: nothing may be removed from a local mount-path fallback. Reconnect original share; if identities differ, cleanup must refuse deletion.
- Resume a B10 checkpoint: matching existing files may be verified, differing ones must be reported; old jobs cannot roll back visible files automatically.

## B13 regression tests (on macOS, disposable test data)
- Change both sort orders, quit and relaunch: date added descending, unknown dates last; column widths retained.
- Old direct-pending marker, target absent: retry on the same mounted share; local marker retired, no foreign temp removed.
- Old marker, matching target: verify SHA-256 and skip, no ownership transfer. Different target: stop once, preserve all files.
- Unavailable SMB share or permission denied: do not retire marker or remove target.
- New interrupted job: test both cleanup options, including missing temp and visible file with an orphaned ownership record; verify unrelated files survive.

## 1.8.0 B1 – macOS validation (only disposable data)
- Run Tests-ausführen.command. Native tests exercise the real shared engine on the local filesystem, exclusive POSIX operations and a mismatched mount guard; they do not simulate an actual SMB server or invoke the graphical cleanup flow.
- Build the universal app, verify arm64/x86_64, open the DMG, confirm it installs and the rescue app ZIP is gone only after a successful final checksum. Force a DMG failure in a disposable copy of the build script and confirm the rescue ZIP remains.
- Start, change sort, quit and relaunch: Date Added descending with unknown last. Create two tabs per pane, navigate different subfolders, go back/forward independently, reorder, quit/relaunch with and without Remember Last Paths. Confirm selection of previous child on parent navigation.
- Toggle inline Quick Look and thumbnails, switch quickly between files and panes, check images/PDF, Escape/Space navigation, Finder-style controls, and memory with a large folder. Verify no thumbnail requests while option is off. Test favorite groups, rename, reorder and remove (no disk changes).
- Test all B16 operations, including multiple selected trash rows, copy/stop/resume/cleanup, Cmd+D, same-volume move and undo, both modes, dark/light and narrow windows.
- On QNAP and Synology, copy at least 100 new files. On unsupported servers expect the method transition at most once after first successful publication per worker; SHA-256 must match independently. Repeat with an existing different same-name sentinel. Disconnect/reconnect and ensure the original mount identity is required. If the mount point changes, resume must stop; do not redirect the old job.
- Interrupt during SMB direct copy, restart, resume; mismatching visible files must never be treated as verified. Interrupt a fresh cleanup by ending the app or disconnecting the disposable NAS, relaunch: Resume remains disabled, Cleanup retries. Both cleanup choices must preserve existing and changed files. Confirm no writes/deletes under unmounted local /Volumes fallback. Resolve ambiguous files manually. Check local and SMB file and folder modification/creation times independently; directory timestamps and SMB creation dates are not guaranteed preserved by current engine.
- Verify new processed/new-copy byte counters against source data and actual elapsed time; ETA is approximate. Test notification permission and completion delivery. Preview a classic job containing existing files, missing files and a conflict; no target changes. Queue, restart, manually load, and start only after verifying mount identities. Check shared history and correct log paths.
- Benchmark directory listing with 100,000 disposable entries and copy small/large files to each NAS. Record CPU, RAM, duration, and real network throughput before/after B1; no performance measurement has been made in Linux.
- Optional update check: configure a controlled public GitHub test repo with a stable semver tag; check error behavior for a nonexistent repo and offline network. No background traffic should occur without an explicit request.

## RC2 – language switch

- Switch DE → EN → DE in File Explorer and File Transfer. Check both panes, column titles, menus and appearance choices.
- Hover every toolbar control, the copy/path buttons, tab close and resize handles. Verify tooltip text and that old visible tooltips are dismissed.
- Open search, favorites, cleanup, NAS connect and batch rename in both languages; cancel potentially destructive operations or use disposable test data.
- Check progress, completion, search summaries, copy preview, notification and disk space labels. Native system dialogs and raw logs may retain the OS/original language.
- Close/reopen to verify language persistence; tab paths, selections, saved jobs and default Date Added descending remain consistent.
- Check minimum window width in Light and Dark modes and both languages.
