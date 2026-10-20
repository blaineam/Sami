# Sami Delete Helper

Mac helper that confirms the system's "Allow Sami to delete…" Photos sheet for a deletion
Sami has just requested. Design, guards, verification status and release steps:
[`docs/DELETE-HELPER.md`](../docs/DELETE-HELPER.md).

```bash
swift test --scratch-path ~/Library/Caches/SamiDeleteHelper/build   # guard logic
Scripts/build-helper.sh --qa                                         # helper + QA host (QA allow-list)
Scripts/qa-vm.sh                                                     # end to end in the macOS QA VM
Scripts/build-dmg.sh                                                 # Developer ID, notarized DMG
```

Build outside iCloud (the scripts default to `~/Library/Caches/SamiDeleteHelper`): signing
fails on build products that fileproviderd has stamped.
