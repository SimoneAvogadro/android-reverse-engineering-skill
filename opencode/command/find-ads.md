---
description: Detect and analyze advertising SDKs in a decoded or decompiled Android app
---

Use the `ad-analysis` skill to detect and analyze the advertising SDKs (and consent frameworks) of this decoded (apktool) or decompiled (jadx) Android app: $ARGUMENTS

Load the skill with the skill tool (id: `ad-analysis`) and follow its workflow: run its `find-ads` script with `--summary` first, then the detailed passes it describes, and finish with the report in the format the skill gives.

If no directory was provided above, ask the user for the path to the apktool or jadx output directory (or its `sources/`) first. If the user only has an APK, decode or decompile it first as the skill explains.
