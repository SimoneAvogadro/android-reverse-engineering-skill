# Using this skill with Cursor

Cursor supports the same `SKILL.md`-based Agent Skills format used by Claude
Code, so this repository works with both tools:

- **Claude Code**: install as a plugin (see the main [README](../README.md)). Files are referenced through the `${CLAUDE_PLUGIN_ROOT}` variable.
- **Cursor**: install the skill with the script below. Paths are rewritten to be relative to the skill directory, which is how Cursor expects a skill to reference its scripts.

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

This installs every skill of the plugin into
`~/.cursor/skills/<skill>/` (or `.cursor/skills/<skill>/` of the project).
Nothing else is written: no command, no rule, no setting.

A project install only needs the `.cursor/skills/` folder it creates: you do
not have to keep this repository inside your project.

## Verify it works

1. Restart Cursor (or reload the window) and open any project.
2. Ask something like *"decompile this APK and extract its API endpoints"*:
   the skill is advertised to the agent through its description and is loaded
   on demand. You can also type `/` in the agent chat and pick
   `android-reverse-engineering`.

There is no separate `/decompile` command for Cursor: the skill itself is
what you invoke.

## Permissions

Cursor asks before it runs a shell command, so it asks before each script of
the skill. What may run without asking is set in Cursor itself, under
**Settings > Agents > Approvals & Execution**. This repository ships no
allow-list for Cursor and the installer changes no setting.

If you add entries there, name the scripts one by one with their full path
(the installer prints where each skill is). Avoid broad patterns, and leave
`install-dep.sh` / `install-dep.ps1` out: it downloads and installs software.

## Uninstall / update

```bash
rm -rf ~/.cursor/skills/android-reverse-engineering   # uninstall (global)

git pull && bash cursor/install.sh                    # update
```

Updating is a clean reinstall: the skill directory is removed and copied
again, so files deleted upstream do not linger.

## Other locations

`--dest DIR` (`-Dest DIR` on Windows) installs into `DIR/skills` instead.
According to Cursor's documentation, `~/.agents/skills/` is read by both the
editor's agent and the terminal agent, so this covers both:

```bash
bash cursor/install.sh --dest ~/.agents
```

## How the adapter works

The Claude Code SKILL.md references its scripts through the
`${CLAUDE_PLUGIN_ROOT}` variable, which only exists inside Claude Code
plugins. Cursor expects a skill to reference its scripts with paths relative
to the skill directory. `cursor/install.sh` therefore:

1. Copies every skill of `plugins/android-reverse-engineering/skills/` (SKILL.md, scripts, references) to the Cursor skills directory.
2. Rewrites every `${CLAUDE_PLUGIN_ROOT}/skills/<skill>/...` reference to the relative `scripts/...` / `references/...` form.
3. Adds a short note after the frontmatter of each `SKILL.md`: paths are relative to the skill directory, and the directory where the skill is installed. Because of that note, re-run the installer if you move the folder.

The same installer (`tools/install-skills.sh` / `.ps1`) also serves
[opencode](../opencode/README.md).

## Status

The layout follows Cursor's documentation (skill directories, `name` equal to
the folder name, relative script paths). The installer is tested on Linux and
on Windows PowerShell 5.1; it has not been tested inside every Cursor version.
If the skill does not show up or a path does not resolve, please open an issue.
