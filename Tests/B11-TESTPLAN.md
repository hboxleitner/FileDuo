# B11 native regression plan

Use disposable data. Run the central build command; both native suites must pass.
- List: move one and several selected files from one pane onto blank space below the entries in another loaded directory on the same volume.
- Repeat in an empty directory and in grid mode. Verify the blank target fills the unused viewport and does not steal folder-row drops.
- Repeat on QNAP/Synology on one mounted share. Verify source and target after each move; Cmd+Z where supported.
- Option-drop copies and retains source. Across volumes ordinary drop must refuse to move.
- Verify original folder-row target and header copy target. Same-directory or descendant drops must be rejected; existing files must not be overwritten.
- Verify selection latency, scrolling and 50:50 pane widths with large directories; compare with B10. No native performance measurement was performed in Linux.
