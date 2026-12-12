# Changelog

## 3.1 / CardCopy 7.0
- Release preparation based on user-tested B11, retaining all interaction and copy behavior.
- Native About panels credit Hermann Boxleitner and ChatGPT by OpenAI; link to the shared GitHub project.
- Version metadata aligned; two Universal DMGs with checksums. FileDuo build 30100; CardCopy build 75.
- Public release distribution: separate Mac-built DMGs, anonymized screenshots, approved freeware terms.

## 3.0 B11
- Native drop destination in the blank area of list/grid views, including empty directories.
- Loaded directory accepted by the existing move orchestration, not just child folders. Reject same-directory and descendant drops. Option copies; existing header copy action retained.
- FileDuo build 30013; CardCopy remains build 74. 181 portable checks passed; native GUI/SMB testing pending.

## 3.0 B10
- Fixed equal pane widths, stable list rows and reserved summary/preview layout.
- Explicit range selection with independent anchor/lead and keyboard-only scrolling.
- AppKit mouse events, native dragging session and registered folder targets; retain original identity/no-overwrite guards and surface rejected drop reasons.
- Indexed selection and deferred folder measurement without clearing unrelated snapshots on each click.
- 170 portable checks passed; native build and GUI/SMB validation pending. FileDuo build 30012; CardCopy remains build 74.

## 3.0 B9
- Suspend inactive workspace rendering and refreshes; reduce polling and per-path SMB icon lookups; background drag preparation and linear-depth drop validation.
- Direct NAS Command-Backspace fallback for files and directories with descriptor-relative safeguards, no additional confirmation.
- Separate folder drop targets; same-volume verified regular-file move fallback with exclusive publication; folder moves require exclusive rename.
- 154 portable checks passed; native build, native tests, SMB/GUI and measured performance pending. FileDuo build 30011, CardCopy build 74.

## 3.0 B8.2
- CardCopy source enumeration and numbered destination candidates use canonical parent spelling.
- Cancellation test retains exact counts and verifies cancellation; failure prints counters and recent fixture logs, exits nonzero.
- Both mandatory test suites and two-DMG workflow retained. FileDuo build 30010, CardCopy build 73. Native validation pending.

## 3.0 B8.1
- Fix unchecked relative-path slicing in the shared directory traversal; handle physical path aliases, preserve leaf symlink checks, reject unrelated paths and log errno on exclusive temp creation failure.
- Keep native safety tests mandatory; report errors without top-level Swift trap and label both build phases.
- Explicit weak captures and Sendable String thumbnail cache key; native warning confirmation pending.
- 135 portable tests passed, including eight new path checks. Two additional native checks added, not executed here. CardCopyKit and B8 Explorer features unchanged.

## 3.0 B8
- Native Trash plus conservative existing SMB recycle folder fallback; exact diagnostics; separate warning and explicit confirmation for unsupported regular-file server removal only.
- Folder-target drag & drop in list/grid, same-volume exclusive moves, Option-copy, target highlighting and existing undo safety. Cross-volume automatic moves remain unsupported.
- One build command, two separate DMGs in one output folder; no suite DMG. CardCopy 7.0 RC1 build 72 remains unchanged.
- 127 portable checks passed; Swift parse and shell syntax verified. Native macOS tests and NAS/GUI behavior pending.

## 3.0 B7
- Based on B5; explicit Command-Backspace handling and file-row focus handoff.
- Restrict shortcut to visible selection; protect text editing, Quick Look, dialogs and repeat events.
- Existing trash implementation and CardCopyKit unchanged. FileDuo build 30007; standalone CardCopy build 72.
- 111 portable checks passed; native keyboard/focus validation pending.

## 3.0 B5
- CardCopy NAS-safe exclusive publication fallback, per-worker method cache and explicit errno diagnostics.
- Pending direct copies are checked before further jobs; no automatic deletion of incomplete final files.
- Native direct-publication regression tests added; 73 existing portable tests passed. Native and NAS validation pending.
- FileDuo build 30005, CardCopy build 72.

## 3.0 B4
- Allow navigation across the existing three main tabs while jobs run; no added header switch or progress indicators.
- Read-only collapsible status below another workspace; keep all existing workspace controls.
- Shared per-user OS operation lease in CardCopyKit, acquired by supported entry points and retained through finalization.
- Three verified DMG build outputs; assemble the suite from the already-built individual apps.
- Standalone CardCopy retains 7.0 RC1 display version, build 71.
- 73 portable checks passed; native validation pending.

## 3.0 B3
- Integrate original CardCopy workspace as third tab through the shared static module.
- Separate embedded preferences, reports, resume journals and hash index; retain standalone paths.
- Use global FileDuo language and appearance in integrated mode.
- Keep workspace alive across idle tabs; single-window host and conservative activity gate.
- Guard delayed Explorer mutations, transfer starts and preview starts against inactive tabs.
- Retain original transfer algorithms and standalone CardCopy tests. Add 22 portable checks.
- Combined installer and cross-process coordination deferred to B4.

## 3.0 B2
- CardCopyKit static module and independent CardCopy host; original worker and tests unchanged.
- Combined test/build launcher for two individual DMGs; third tab and suite DMG pending.

## 3.0 B1
- Organize source by responsibility; extract transfer store, app entry point, preview/search and UI helpers.
- Preserve copy engine and original icon.
- Update build/test paths; archive historical notes.
- CardCopy integration pending original source.
