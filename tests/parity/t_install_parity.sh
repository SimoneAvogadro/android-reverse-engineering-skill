#!/usr/bin/env bash
# t_install_parity.sh -- the PowerShell skill installers (opencode\install.ps1,
# cursor\install.ps1 -> tools\install-skills.ps1, Windows PowerShell 5.1) must install the
# same tree as their bash twins, byte for byte: same skills, same rewritten paths, same
# note, same commands, no BOM. Everything goes to a temporary directory through --dest /
# -Dest, never to the real ~/.config/opencode or ~/.cursor. SKIP without PowerShell.
# For Cursor the note of each SKILL.md carries the install directory, which differs by
# platform: that one sentence is cut before comparing, after checking it is there.
set -uo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
have_ps || skip "PowerShell not available (ARE_PS=$ARE_PS)"
command -v wslpath >/dev/null 2>&1 || skip "wslpath not available"

REPO=$(cd "$TESTS_DIR/.." && pwd)
mktemp_dir tmp

for target in opencode cursor; do
  bash "$REPO/$target/install.sh" --dest "$tmp/sh-$target" > "$tmp/sh-$target.out" 2>&1 ||
    { cat "$tmp/sh-$target.out"; echo "FAIL: $target/install.sh failed"; exit 1; }

  mkdir -p "$tmp/ps-$target"
  bash "$TESTS_DIR/parity/ps.sh" "$REPO/$target/install.ps1" -Dest "$(wslpath -w "$tmp/ps-$target")" \
    > "$tmp/ps-$target.out" 2>&1 ||
    { cat "$tmp/ps-$target.out"; echo "FAIL: $target/install.ps1 failed"; exit 1; }
  [ -f "$tmp/ps-$target/skills/android-reverse-engineering/SKILL.md" ] ||
    { cat "$tmp/ps-$target.out"; echo "FAIL: $target/install.ps1 did not install into the temporary directory"; exit 1; }

  if [ "$target" = cursor ]; then
    for side in sh ps; do
      for md in "$tmp/$side-cursor"/skills/*/SKILL.md; do
        grep -q ' This skill is installed in `[^`]*`\.' "$md" ||
          { echo "FAIL: no install directory in the note of $md"; exit 1; }
        sed 's/ This skill is installed in `[^`]*`\.//' "$md" > "$md.cut" && mv "$md.cut" "$md"
      done
    done
    [ ! -e "$tmp/ps-cursor/commands" ] || { echo "FAIL: cursor/install.ps1 installed commands"; exit 1; }
    if grep -q '"action"' "$tmp/ps-cursor.out"; then
      echo "FAIL: cursor/install.ps1 printed permission rules"; exit 1
    fi
  fi

  if ! diff -r "$tmp/sh-$target" "$tmp/ps-$target" > "$tmp/diff" 2>&1; then
    head -40 "$tmp/diff"
    echo "FAIL: $target: install.sh and install.ps1 installed different trees"
    exit 1
  fi
done

# opencode: same number of skill / read rules; no rule for a script that installs
# software or signs an APK.
count() { grep -c "\"action\": \"$1\"" "$2"; }
for kind in skill read; do
  [ "$(count "$kind" "$tmp/sh-opencode.out")" = "$(count "$kind" "$tmp/ps-opencode.out")" ] ||
    { echo "FAIL: different number of $kind rules"; exit 1; }
done
if grep '"action": "shell"' "$tmp/ps-opencode.out" | grep -qE 'install-dep|rebuild-apk'; then
  echo "FAIL: opencode/install.ps1 allows a script that installs software or signs an APK"
  exit 1
fi
echo "sh and ps1 installs are identical (opencode $(find "$tmp/sh-opencode" -type f | wc -l) files, cursor $(find "$tmp/sh-cursor" -type f | wc -l) files)"
