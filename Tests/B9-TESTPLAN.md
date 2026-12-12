# B9 native acceptance test plan

Only disposable data, independent backup. Run the central build command; both test suites must pass. Test both applications, architectures and DMGs as available.

1. Compare B8.2 and B9 on the same local and SMB folders, same settings and view. Measure cold/warm folder opening, scrolling and selection with many files; repeat before and after visiting CardCopy; check idle CPU in Activity Monitor. Optional FILEDUO_PERF=1 timings in README. Record file count and elapsed time. No guaranteed speedup yet.
2. Test inactive workspace updates, switching tabs during copy, pause/resume, external lock exclusion, returning to Explorer, refresh and mount changes.
3. Test local Trash, NAS file/folder Command-Backspace, mixed selection and nonempty directories. Confirm actual NAS recycle recovery independently; removal may be permanent. Test denied permissions and nested symbolic links/mounts with disposable fixtures. Check logs and partial outcomes.
4. Test single and multiple files onto folder rows in list/grid, both panes and same pane, existing target, self/descendant drops, Option-copy, undo. Test same-volume folder rename; unsupported rename should preserve folder. Test regular-file SMB fallback and connection interruption; source must not be removed before verification. Inspect partial destinations/markers. Cross-volume default move must refuse; Option-copy works independently. Header/empty pane drop copies.
5. Recheck File Transfer and both CardCopy forms, source preservation, no overwrite, reports and resume. Stop all jobs before quitting. No public release until native tests pass.
