# CardCopyKit – 7.0 / FileDuo 3.1

Single source for both hosts: the standalone `../CardCopy/CardCopyApp.swift` and the embedded `../Quellcode/CardCopy/CardCopyTab.swift`. Both compile the same static Swift module per architecture, with the original CardCopy icon and optional native Liquid Glass SDK flag. No separate installation of CardCopy or a dynamic library is required for FileDuo.

## Host-specific differences

- Standalone CardCopy retains its original bundle identifier, system language, settings keys, report/resume/index locations and independent appearance picker.
- The FileDuo host is recognized by the exact existing bundle identifier `local.foldercopy.light`. It follows FileDuo DE/EN and appearance. CardCopy's own appearance control maps to the global FileDuo preference; its Liquid Glass setting remains separate.
- Embedded settings: `local.foldercopy.light.CardCopy` defaults suite, `CardCopyKit.` key prefix. Embedded reports, resume journal and SHA-256 index: `~/Library/Application Support/FileDuo/CardCopy/`. No automatic migration or merging of standalone CardCopy data.
- The original workspace remains internal to CardCopyKit; the public root exposes a busy binding. The worker's production storage path is routed to the host-specific directory; its original test-directory override, algorithms and original tests are retained.
- B4 allows cross-tab navigation during work. CardCopy supplies a read-only status callback, and original controls remain in the CardCopy workspace. Both updated apps use the same per-user OS operation lease. Older or external apps are not protected. Do not close or quit while jobs run; stop and let the worker finish first.

Native compilation and both original test suites are required on macOS. See [license](../LICENSE.md) and [privacy](../PRIVACY.md). Historical drafts are archived and are not the current terms.
