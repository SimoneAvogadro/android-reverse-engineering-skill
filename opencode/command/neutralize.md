---
description: Neutralize tracker/ad SDK entry points in an Android APK for enterprise deployment
---

Use the `sdk-neutralizer` skill to neutralize the tracker and ad SDK entry points of this Android APK (or XAPK/APKM/APKS bundle), producing a sanitized APK for enterprise sideloading: $ARGUMENTS

Load the skill with the skill tool (id: `sdk-neutralizer`) and follow its workflow from Phase 0, in order. Two steps of that workflow are mandatory and must not be skipped:

1. **Responsible use warning first.** Before any technical step, present the side effects and the legal notice of the skill, and wait for the user to explicitly confirm that they are authorized to modify this app. If the user declines or is unsure, stop.
2. **Dry run before patching.** Show the user what will be patched and get explicit confirmation before applying any change.

If no file path was provided above, ask the user for the path to the APK or split bundle first (after the warning has been accepted).
