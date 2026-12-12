# CardCopy host boundary (B3)

`CardCopyTab.swift` embeds the public `CardCopyRootView` from CardCopyKit. It passes the selected FileDuo language and a synchronous busy-state binding. No import/copy algorithms live here. The original workspace is mounted on first visit and kept alive while switching idle tabs. B3 locks main-tab switching during active work; a shared cross-process coordinator and background job dashboard remain future work.
