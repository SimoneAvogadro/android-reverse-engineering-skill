# Using these skills with opencode

[opencode](https://opencode.ai) has first-class support for the same
`SKILL.md`-based Agent Skills format used by Claude Code, so this repository
works with both tools:

- **Claude Code**: install as a plugin (see the main [README](../README.md)). Files are referenced through the `${CLAUDE_PLUGIN_ROOT}` variable.
- **opencode**: install the four skills and their commands with the script below. Paths are rewritten to be relative to each skill directory, which is how opencode resolves them.

The installer always copies from the canonical skills under
`plugins/android-reverse-engineering/skills/`, so both tools share one source
of truth — pull the latest master and re-run
the installer to update.

## Install

```bash
git clone https://github.com/SimoneAvogadro/android-reverse-engineering-skill
cd android-reverse-engineering-skill

bash opencode/install.sh              # global: ~/.config/opencode (all projects)
# or
bash opencode/install.sh --project    # current project only: ./.opencode/
```

Linux and macOS use `install.sh`; on Windows use `install.ps1` (see
[Windows](#windows)).

This installs, under `~/.config/opencode/` (global) or `.opencode/` (project):

| Skill (`skills/<id>/`) | Command (`commands/<name>.md`) | What it does |
|---|---|---|
| `android-reverse-engineering` | `/decompile` | Decompile, analyze the structure, extract the HTTP APIs |
| `tracker-analysis` | `/find-trackers` | Detect and analyze analytics/tracker SDKs |
| `ad-analysis` | `/find-ads` | Detect and analyze advertising SDKs and consent frameworks |
| `sdk-neutralizer` | `/neutralize` | Neutralize tracker/ad SDK entry points and rebuild the APK |

The four skills are always installed together, side by side: their scripts
call each other (`find-ads.sh` and `find-trackers.sh` run the audit engine and
read the SDK registry of `sdk-neutralizer`; the neutralizer uses `install-dep.sh`
of `android-reverse-engineering`). Do not copy only one of them.

opencode discovers both automatically — no configuration file changes are
required for basic use.

## Verify it works

1. Start `opencode` in any directory.
2. Run `/decompile path/to/app.apk`, or simply ask something like
   *"decompile this APK and extract its API endpoints"* — the skill is
   advertised to the model through its description and is loaded on demand.
3. You can also reference a skill explicitly in a prompt, e.g. `@android-reverse-engineering`.

## Permissions (optional)

By default opencode asks for confirmation before running shell commands and
loading skills. If you want the skills' read-only scripts to run without a
prompt, add the rules that the installer prints at the end of its run to your
`opencode.json` / `opencode.jsonc` (global: `~/.config/opencode/`, project:
alongside `.opencode/`). They look like this (shortened; the installer prints
the full list, with the paths of your installation):

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "permissions": [
    { "action": "skill", "resource": "android-reverse-engineering", "effect": "allow" },
    { "action": "skill", "resource": "tracker-analysis", "effect": "allow" },
    // ... one "skill" rule per skill
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/check-deps.sh", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/decompile.sh *", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/tracker-analysis/scripts/find-trackers.sh *", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/sdk-neutralizer/scripts/decode-apk.sh *", "effect": "allow" },
    // ... one "shell" rule per script
    { "action": "read", "resource": "/home/you/.config/opencode/skills/android-reverse-engineering/*", "effect": "allow" }
    // ... one "read" rule per skill
  ]
}
```

How these rules are built, and why:

- **One rule per script, with its full path.** There is no wildcard in the
  command or in the path, so a rule cannot match any other command. Do not
  shorten them to a pattern such as `bash *android-reverse-engineering/scripts/*`:
  that would also allow any `bash` command line that merely contains that text.
- **The only `*` is the argument list** of each script (the file to decompile,
  the options). `check-deps.sh` takes no arguments, so its rule has none.
- **Only scripts that read their input** and write a report or a new output
  directory are listed: `check-deps`, `fingerprint`, `decompile`,
  `find-api-calls`, `recover-kotlin-names`, `lookup-name`, `asc-query`,
  `find-trackers`, `find-ads`, `check-neutralize-deps`, `decode-apk`,
  `detect-protection`, `detect-adwrapper`, `registry-query`.
- **Never in the list, so opencode keeps asking:**
  - `install-dep.sh`: it downloads and installs software;
  - `neutralize.sh` and `rebuild-apk.sh`: they modify the decoded app, then
    build and sign an APK. The neutralizer workflow asks for your explicit
    confirmation at these points anyway;
  - `registry-scan.py` (run through `python3`), and `jadx`, `java` or any
    other command the agent runs directly.
- The paths are the ones of your installation: copy the rules from the
  installer output, not from this example. A rule applies only when the
  command has exactly that form.

`install.ps1` prints the same list for the `.ps1` scripts, in the form the
skills use to call them on Windows (`& "C:\\...\\scripts\\decompile.ps1" *`).

## Uninstall / update

```bash
cd ~/.config/opencode               # or .opencode in the project
rm -rf skills/android-reverse-engineering skills/tracker-analysis \
       skills/ad-analysis skills/sdk-neutralizer
rm -f  commands/decompile.md commands/find-trackers.md \
       commands/find-ads.md commands/neutralize.md          # uninstall

git pull && bash opencode/install.sh                        # update
```

Updating is a clean reinstall: each skill directory is removed and copied
again, so files deleted upstream do not linger. Remove the permission rules
from `opencode.json` by hand if you added them.

## How the adapter works

The Claude Code skills reference their scripts through the
`${CLAUDE_PLUGIN_ROOT}` variable, which only exists inside Claude Code
plugins. opencode instead resolves paths written in a `SKILL.md` relative to
the directory containing it. The installer (`opencode/install.sh`, which runs
the shared `tools/install-skills.sh`, also used for [Cursor](../cursor/README.md))
therefore:

1. Copies every skill of `plugins/android-reverse-engineering/skills/` (SKILL.md, scripts, references, and the SDK registry of `sdk-neutralizer`) to the opencode skills directory.
2. Rewrites every `${CLAUDE_PLUGIN_ROOT}/skills/<skill>/...` reference: the files of the skill itself become `scripts/...` / `references/...`; the files of another skill become `../<skill>/...`.
3. Adds a short note after the frontmatter of each `SKILL.md` telling the agent to resolve those relative paths against the skill base directory (which opencode provides when the skill loads).
4. Copies the commands of `opencode/command/`. They are short opencode-format commands that load the matching skill and pass `$ARGUMENTS`; the workflow itself stays in the skill.

## Windows

Use the PowerShell installer (Windows PowerShell 5.1 or PowerShell 7). It does
the same as `install.sh`:

```powershell
.\opencode\install.ps1              # global: ~/.config/opencode (all projects)
.\opencode\install.ps1 -Project     # current project only: .\.opencode\
```

opencode also discovers `~/.claude/skills` and `.claude/skills`, but this
repository's skills are not directly usable from there because of the
`${CLAUDE_PLUGIN_ROOT}` references: install them with one of the two scripts.
