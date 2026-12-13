#!/usr/bin/env bash
# t_opencode_parity.sh -- opencode/install.ps1 (Windows PowerShell 5.1) must install the
# same tree as opencode/install.sh, byte for byte: same skills, same rewritten paths, same
# note, same commands, no BOM. Both install into a temporary directory through
# XDG_CONFIG_HOME, never into the real ~/.config/opencode. SKIP without PowerShell.
set -uo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
have_ps || skip "PowerShell not available (ARE_PS=$ARE_PS)"
command -v wslpath >/dev/null 2>&1 || skip "wslpath not available"

REPO=$(cd "$TESTS_DIR/.." && pwd)
mktemp_dir tmp

XDG_CONFIG_HOME="$tmp/sh" bash "$REPO/opencode/install.sh" > "$tmp/sh.out" 2>&1 ||
  { cat "$tmp/sh.out"; echo "FAIL: install.sh failed"; exit 1; }

# PowerShell gets the destination as a Windows path.
mkdir -p "$tmp/ps"
XDG_CONFIG_HOME="$(wslpath -w "$tmp/ps")" WSLENV="${WSLENV:+$WSLENV:}XDG_CONFIG_HOME" \
  bash "$TESTS_DIR/parity/ps.sh" "$REPO/opencode/install.ps1" > "$tmp/ps.out" 2>&1 ||
  { cat "$tmp/ps.out"; echo "FAIL: install.ps1 failed"; exit 1; }

[ -f "$tmp/ps/opencode/skills/android-reverse-engineering/SKILL.md" ] ||
  { cat "$tmp/ps.out"; echo "FAIL: install.ps1 did not install into the temporary directory"; exit 1; }

if ! diff -r "$tmp/sh/opencode" "$tmp/ps/opencode" > "$tmp/diff" 2>&1; then
  head -40 "$tmp/diff"
  echo "FAIL: install.sh and install.ps1 installed different trees"
  exit 1
fi

# Same number of permission rules of each kind for the scripts both platforms have.
count() { grep -c "\"action\": \"$1\"" "$2"; }
for kind in skill read; do
  [ "$(count "$kind" "$tmp/sh.out")" = "$(count "$kind" "$tmp/ps.out")" ] ||
    { echo "FAIL: different number of $kind rules"; exit 1; }
done
if grep '"action": "shell"' "$tmp/ps.out" | grep -qE 'install-dep|rebuild-apk'; then
  echo "FAIL: install.ps1 allows a script that installs software or signs an APK"
  exit 1
fi
echo "sh and ps1 installs are identical ($(find "$tmp/sh/opencode" -type f | wc -l) files)"
