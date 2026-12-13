# Using this skill with opencode

[opencode](https://opencode.ai) has first-class support for the same
`SKILL.md`-based Agent Skills format used by Claude Code, so this repository
works with both tools:

- **Claude Code**: install as a plugin (see the main [README](../README.md)). Files are referenced through the `${CLAUDE_PLUGIN_ROOT}` variable.
- **opencode**: install the skill and the `/decompile` command with the script below. Paths are rewritten to be relative to the skill directory, which is how opencode resolves them.

The installer always copies from the single canonical skill under
`plugins/android-reverse-engineering/skills/android-reverse-engineering/`,
so both tools share one source of truth — pull the latest master and re-run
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

This installs:

| Component | Global location | Project location |
|---|---|---|
| Skill | `~/.config/opencode/skills/android-reverse-engineering/` | `.opencode/skills/android-reverse-engineering/` |
| Command | `~/.config/opencode/commands/decompile.md` | `.opencode/commands/decompile.md` |

opencode discovers both automatically — no configuration file changes are
required for basic use.

## Verify it works

1. Start `opencode` in any directory.
2. Run `/decompile path/to/app.apk`, or simply ask something like
   *"decompile this APK and extract its API endpoints"* — the skill is
   advertised to the model through its description and is loaded on demand.
3. You can also reference it explicitly in a prompt with `@android-reverse-engineering`.

## Permissions (optional)

By default opencode asks for confirmation before running shell commands and
loading skills. If you want the skill's read-only scripts to run without a
prompt, add the rules that the installer prints at the end of its run to your
`opencode.json` / `opencode.jsonc` (global: `~/.config/opencode/`, project:
alongside `.opencode/`). They look like this:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "permissions": [
    { "action": "skill", "resource": "android-reverse-engineering", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/check-deps.sh", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/fingerprint.sh *", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/decompile.sh *", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/find-api-calls.sh *", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/recover-kotlin-names.sh *", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/lookup-name.sh *", "effect": "allow" },
    { "action": "shell", "resource": "bash /home/you/.config/opencode/skills/android-reverse-engineering/scripts/asc-query.sh *", "effect": "allow" },
    { "action": "read", "resource": "/home/you/.config/opencode/skills/android-reverse-engineering/*", "effect": "allow" }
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
- **`install-dep.sh` is not in the list.** It downloads and installs software,
  so opencode keeps asking before it runs. The same holds for `jadx`, `java`
  and any other command the agent runs directly.
- The paths are the ones of your installation: copy the rules from the
  installer output, not from this example. A rule applies only when the
  command has exactly that form.

`install.ps1` prints the same list for the `.ps1` scripts, in the form the
skill uses to call them on Windows (`& "C:\...\scripts\decompile.ps1" *`).

## Uninstall / update

```bash
rm -rf ~/.config/opencode/skills/android-reverse-engineering \
       ~/.config/opencode/commands/decompile.md     # uninstall

git pull && bash opencode/install.sh                # update
```

## How the adapter works

The Claude Code SKILL.md references its scripts through the
`${CLAUDE_PLUGIN_ROOT}` variable, which only exists inside Claude Code
plugins. opencode instead resolves paths written in a `SKILL.md` relative to
the directory containing it. `opencode/install.sh` (which runs the shared
`tools/install-skills.sh`, also used for [Cursor](../cursor/README.md)) therefore:

1. Copies `plugins/.../skills/android-reverse-engineering/` (SKILL.md, scripts, references) to the opencode skills directory.
2. Rewrites every `${CLAUDE_PLUGIN_ROOT}/skills/android-reverse-engineering/…` reference to the relative `scripts/…` / `references/…` form.
3. Adds a short note after the frontmatter telling the agent to resolve those relative paths against the skill base directory (which opencode provides when the skill loads).

## Windows

Use the PowerShell installer (Windows PowerShell 5.1 or PowerShell 7). It does
the same as `install.sh`:

```powershell
.\opencode\install.ps1              # global: ~/.config/opencode (all projects)
.\opencode\install.ps1 -Project     # current project only: .\.opencode\
```

opencode also discovers `~/.claude/skills` and `.claude/skills`, but this
repository's skill is not directly usable from there because of the
`${CLAUDE_PLUGIN_ROOT}` references: install it with one of the two scripts.
