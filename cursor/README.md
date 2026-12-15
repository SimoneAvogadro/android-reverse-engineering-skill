# Using these skills with Cursor

Cursor supports the same `SKILL.md`-based Agent Skills format used by Claude
Code, so this repository works with both tools:

- **Claude Code**: install as a plugin (see the main [README](../README.md)). Files are referenced through the `${CLAUDE_PLUGIN_ROOT}` variable.
- **Cursor**: install the four skills with the script below. Paths are rewritten to be relative to each skill directory, which is how Cursor expects a skill to reference its scripts.

The installer always copies from the canonical skills under
`plugins/android-reverse-engineering/skills/`, so both tools share one source
of truth: pull the latest master and re-run the installer to update.

## Install

```bash
git clone https://github.com/SimoneAvogadro/android-reverse-engineering-skill
cd android-reverse-engineering-skill

bash cursor/install.sh              # global: ~/.cursor/skills (all projects)
# or
bash cursor/install.sh --project    # current project only: ./.cursor/skills
```

On Windows (Windows PowerShell 5.1 or PowerShell 7):

```powershell
.\cursor\install.ps1              # global: ~/.cursor/skills (all projects)
.\cursor\install.ps1 -Project     # current project only: .\.cursor\skills
```

This installs the four skills of the plugin into
`~/.cursor/skills/<skill>/` (or `.cursor/skills/<skill>/` of the project):

| Skill | What it does |
|---|---|
| `android-reverse-engineering` | Decompile, analyze the structure, extract the HTTP APIs |
| `tracker-analysis` | Detect and analyze analytics/tracker SDKs |
| `ad-analysis` | Detect and analyze advertising SDKs and consent frameworks |
| `sdk-neutralizer` | Neutralize tracker/ad SDK entry points and rebuild the APK |

Nothing else is written: no command, no rule, no setting.

The four skills are always installed together, side by side: their scripts
call each other (`find-ads.sh` and `find-trackers.sh` run the audit engine and
read the SDK registry of `sdk-neutralizer`; the neutralizer uses `install-dep.sh`
of `android-reverse-engineering`). Do not copy only one of them.

A project install only needs the `.cursor/skills/` folder it creates: you do
not have to keep this repository inside your project.

## Verify it works

1. Restart Cursor (or reload the window) and open any project.
2. Ask something like *"decompile this APK and extract its API endpoints"* or
   *"which trackers does this app contain?"*: the skills are advertised to the
   agent through their descriptions and are loaded on demand. You can also
   type `/` in the agent chat and pick one, e.g. `android-reverse-engineering`.

There are no separate `/decompile`, `/find-trackers`, `/find-ads` or
`/neutralize` commands for Cursor: the skills themselves are what you invoke.
The `sdk-neutralizer` skill starts with a responsible-use warning and asks
for your confirmation before it patches anything.

## Permissions

Cursor asks before it runs a shell command, so it asks before each script of
the skills. What may run without asking is set in Cursor itself, under
**Settings > Agents > Approvals & Execution**. This repository ships no
allow-list for Cursor and the installer changes no setting.

If you add entries there, name the scripts one by one with their full path
(the installer prints where each skill is). Avoid broad patterns, and leave
out the scripts that install software or change an app: `install-dep`,
`neutralize.sh`, `rebuild-apk`.

## Uninstall / update

```bash
cd ~/.cursor/skills                 # or .cursor/skills in the project
rm -rf android-reverse-engineering tracker-analysis \
       ad-analysis sdk-neutralizer                    # uninstall

git pull && bash cursor/install.sh                    # update
```

Updating is a clean reinstall: each skill directory is removed and copied
again, so files deleted upstream do not linger.

## Other locations

`--dest DIR` (`-Dest DIR` on Windows) installs into `DIR/skills` instead.
According to Cursor's documentation, `~/.agents/skills/` is read by both the
editor's agent and the terminal agent, so this covers both:

```bash
bash cursor/install.sh --dest ~/.agents
```

## How the adapter works

The Claude Code skills reference their scripts through the
`${CLAUDE_PLUGIN_ROOT}` variable, which only exists inside Claude Code
plugins. Cursor expects a skill to reference its scripts with paths relative
to the skill directory. `cursor/install.sh` therefore:

1. Copies every skill of `plugins/android-reverse-engineering/skills/` (SKILL.md, scripts, references, and the SDK registry of `sdk-neutralizer`) to the Cursor skills directory.
2. Rewrites every `${CLAUDE_PLUGIN_ROOT}/skills/<skill>/...` reference: the files of the skill itself become `scripts/...` / `references/...`; the files of another skill become `../<skill>/...`.
3. Adds a short note after the frontmatter of each `SKILL.md`: paths are relative to the skill directory, and the directory where the skill is installed. Because of that note, re-run the installer if you move the folder.

The same installer (`tools/install-skills.sh` / `.ps1`) also serves
[opencode](../opencode/README.md).

## Status

The layout follows Cursor's documentation (skill directories, `name` equal to
the folder name, relative script paths). The installer is tested on Linux and
on Windows PowerShell 5.1; it has not been tested inside every Cursor version.
If a skill does not show up or a path does not resolve, please open an issue.
