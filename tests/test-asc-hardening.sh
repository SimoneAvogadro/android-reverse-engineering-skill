#!/usr/bin/env bash
# Regression tests for the ASC (droidasc) integration hardening.
#
# Self-contained: uses a fake `droidasc` command, so neither droidasc nor a
# real APK is needed. Run from anywhere:
#   bash tests/test-asc-hardening.sh
#
# Covered:
#   S1  nothing is ever executed from the current directory
#       (no `python -m droidasc`, no inline Python)
#   S2  class names cannot escape <output>/sources/
#   A1  --engine asc is single-class only; --class needs --engine asc
#   asc-query argument handling (--gui refused, options passed through)
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/android-reverse-engineering/skills/android-reverse-engineering/scripts"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/asc-hardening-test-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; }

# expect_rc <description> <expected exit code> <command...>
# Leaves the combined output in $OUT.
OUT=""
expect_rc() {
  local desc="$1" want="$2"
  shift 2
  local rc=0
  OUT=$("$@" 2>&1) || rc=$?
  if [[ "$rc" -eq "$want" ]]; then
    ok "$desc"
  else
    bad "$desc" "exit code $rc, expected $want. Output: ${OUT:0:300}"
  fi
}

expect_out() {
  local desc="$1" needle="$2"
  if [[ "$OUT" == *"$needle"* ]]; then ok "$desc"; else bad "$desc" "missing '$needle' in: ${OUT:0:300}"; fi
}

# --- Fixtures -----------------------------------------------------------

# A PATH without any real droidasc, but with the basic tools the scripts need.
BASE_PATH="/usr/bin:/bin"

# Fake droidasc: logs its arguments, writes the -o file for getclass.
FAKE_BIN="$WORK/fakebin"
ASC_LOG="$WORK/asc.log"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/droidasc" <<FAKE
#!/usr/bin/env bash
{ printf '[%s] ' "\$@"; echo; } >> "$ASC_LOG"
if [[ "\${1:-}" == "getclass" && "\${2:-}" == "-o" ]]; then
  case "\$6" in
    'Lcom/nope/Nope;') echo "Error: Class \$6 not found in APK." >&2; exit 1 ;;
  esac
  echo "class Fake {}" > "\$3"
  echo "SOURCE-ON-STDOUT"
fi
exit 0
FAKE
chmod +x "$FAKE_BIN/droidasc"

# Hostile working directory: Python modules that must never be imported.
HOSTILE="$WORK/hostile"
MARKER="$WORK/PWNED"
mkdir -p "$HOSTILE/droidasc"
payload="open('$MARKER', 'a').write('pwned\n'); print('PWNED')"
echo "$payload" > "$HOSTILE/droidasc/__main__.py"
echo "$payload" > "$HOSTILE/droidasc/__init__.py"
for mod in subprocess os venv ensurepip pip; do
  echo "$payload" > "$HOSTILE/$mod.py"
done
: > "$HOSTILE/app.apk"
APK="$HOSTILE/app.apk"

run_in_hostile() {
  local path="$1"
  shift
  (cd "$HOSTILE" && PATH="$path" "$@")
}

not_pwned() {
  local desc="$1"
  if [[ -e "$MARKER" || "$OUT" == *PWNED* ]]; then
    bad "$desc" "code from the working directory was executed"
    rm -f "$MARKER"
  else
    ok "$desc"
  fi
}

# --- S1: nothing runs from the current directory ------------------------

if command -v python3 >/dev/null 2>&1; then
  # Sanity check: the planted module really would run with `python3 -m`.
  OUT=$(cd "$HOSTILE" && python3 -m droidasc --help 2>&1) || true
  if [[ -e "$MARKER" ]]; then ok "S1 fixture is live (python3 -m droidasc runs the planted module)"; else bad "S1 fixture is not live"; fi
  rm -f "$MARKER"
else
  echo "skip - python3 not found: S1 checks are weaker without it"
fi

OUT=$(run_in_hostile "$BASE_PATH" bash "$SCRIPTS/check-deps.sh" 2>&1) || true
not_pwned "S1 check-deps.sh does not execute ./droidasc"
expect_out "S1 check-deps.sh reports ASC as missing optional" "INSTALL_OPTIONAL:asc"

expect_rc "S1 decompile.sh --engine asc fails cleanly without droidasc" 1 \
  run_in_hostile "$BASE_PATH" bash "$SCRIPTS/decompile.sh" --engine asc --class com.example.Foo -o "$WORK/out-s1" "$APK"
not_pwned "S1 decompile.sh --engine asc does not execute ./droidasc"

expect_rc "S1 asc-query.sh fails cleanly without droidasc" 1 \
  run_in_hostile "$BASE_PATH" bash "$SCRIPTS/asc-query.sh" "$APK" getmanifest
not_pwned "S1 asc-query.sh does not execute ./droidasc"

OUT=$(run_in_hostile "$FAKE_BIN:$BASE_PATH" bash "$SCRIPTS/check-deps.sh" 2>&1) || true
not_pwned "S1 check-deps.sh with droidasc installed does not import from cwd"
expect_out "S1 check-deps.sh detects the droidasc command" "[OK] ASC detected (droidasc)"

if grep -nE 'python3? +(-[A-Za-z]+ +)*-m +droidasc' "$SCRIPTS"/*.sh "$SCRIPTS"/*.ps1 | grep -v '^[^:]*:[0-9]*: *#' >/dev/null; then
  bad "S1 no script invokes 'python -m droidasc'"
else
  ok "S1 no script invokes 'python -m droidasc'"
fi

# --- A1: single-class only ----------------------------------------------

WITH_ASC="$FAKE_BIN:$BASE_PATH"

expect_rc "A1 --engine asc without --class is an error" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc -o "$WORK/out-a1" "$APK"
expect_out "A1 the error points to asc-query.sh" "asc-query.sh"
[[ ! -e "$WORK/out-a1" ]] && ok "A1 no output directory is created" || bad "A1 no output directory is created"

expect_rc "A4 --class with the default engine is an error" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --class com.example.Foo -o "$WORK/out-a4" "$APK"

: > "$HOSTILE/lib.jar"
expect_rc "A1 --engine asc rejects non-APK input" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc --class a.B -o "$WORK/out-a1" "$HOSTILE/lib.jar"

# --- S2: class names stay inside sources/ -------------------------------

OUTDIR="$WORK/out-s2"

good_class() {
  local input="$1" rel="$2" descriptor="$3"
  : > "$ASC_LOG"
  expect_rc "S2 accepts '$input'" 0 \
    run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc --class "$input" -o "$OUTDIR" "$APK"
  if [[ -s "$OUTDIR/sources/$rel" ]]; then ok "S2 '$input' -> sources/$rel"; else bad "S2 '$input' -> sources/$rel" "file missing"; fi
  if grep -qF "[$descriptor]" "$ASC_LOG"; then ok "S2 '$input' is passed to droidasc as $descriptor"; else bad "S2 '$input' is passed to droidasc as $descriptor" "$(cat "$ASC_LOG")"; fi
}

good_class 'com.example.MainActivity'     'com/example/MainActivity.java' 'Lcom/example/MainActivity;'
good_class 'Lcom/example/api/Client;'     'com/example/api/Client.java'   'Lcom/example/api/Client;'
good_class 'com/example/Outer$Inner'      'com/example/Outer$Inner.java'  'Lcom/example/Outer$Inner;'
good_class 'Login'                        'Login.java'                    'LLogin;'
good_class 'LLib/Foo;'                    'Lib/Foo.java'                  'LLib/Foo;'
good_class 'LL/a;'                        'L/a.java'                      'LL/a;'
good_class 'com.example.-$$Lambda$Foo$1'  'com/example/-$$Lambda$Foo$1.java' 'Lcom/example/-$$Lambda$Foo$1;'

if [[ "$OUT" != *SOURCE-ON-STDOUT* ]]; then ok "S2 the class source is not echoed to the terminal"; else bad "S2 the class source is not echoed to the terminal"; fi

bad_class() {
  local input="$1"
  : > "$ASC_LOG"
  expect_rc "S2 rejects '$input'" 1 \
    run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc --class "$input" -o "$WORK/out-bad" "$APK"
  if [[ -s "$ASC_LOG" ]]; then bad "S2 '$input' never reaches droidasc" "$(cat "$ASC_LOG")"; else ok "S2 '$input' never reaches droidasc"; fi
}

bad_class 'L../../../../tmp/asc-hardening-x;'
bad_class '../../x'
bad_class '/etc/asc-hardening-x'
bad_class 'L/abs/Path;'
bad_class 'com..example.Foo'
bad_class 'com/example/'
bad_class 'a b'
bad_class 'a;b'
bad_class 'com.example.Foo;rm'
bad_class '$(touch x)'
bad_class 'L;'

[[ ! -e "$WORK/out-bad" ]] && ok "S2 rejected names create nothing" || bad "S2 rejected names create nothing" "$(find "$WORK/out-bad")"

# Names starting with '-' are valid class names but must not become options.
: > "$ASC_LOG"
expect_rc "S2 '-o' is treated as a class name, not an option" 0 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc --class '-o' -o "$OUTDIR" "$APK"
if grep -qF '[--] ' "$ASC_LOG" && grep -qF '[L-o;]' "$ASC_LOG"; then ok "S2 option injection is neutralised (-- and descriptor form)"; else bad "S2 option injection is neutralised" "$(cat "$ASC_LOG")"; fi

# A symlink inside a pre-existing output tree must not redirect the write.
mkdir -p "$WORK/out-link/sources" "$WORK/elsewhere"
ln -s "$WORK/elsewhere" "$WORK/out-link/sources/evil"
expect_rc "S2 refuses to follow a symlinked package directory" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc --class evil.Foo -o "$WORK/out-link" "$APK"
[[ -z "$(ls -A "$WORK/elsewhere")" ]] && ok "S2 nothing written through the symlink" || bad "S2 nothing written through the symlink"

mkdir -p "$WORK/out-link2/sources/pkg"
ln -s "$WORK/elsewhere/target.java" "$WORK/out-link2/sources/pkg/Foo.java"
expect_rc "S2 refuses to overwrite a symlinked output file" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc --class pkg.Foo -o "$WORK/out-link2" "$APK"
[[ ! -e "$WORK/elsewhere/target.java" ]] && ok "S2 nothing written through the file symlink" || bad "S2 nothing written through the file symlink"

expect_rc "droidasc failure is reported (class not found)" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/decompile.sh" --engine asc --class com.nope.Nope -o "$OUTDIR" "$APK"

# --- asc-query ----------------------------------------------------------

: > "$ASC_LOG"
expect_rc "asc-query passes droidasc options through" 0 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/asc-query.sh" app.apk findrefs method --class com.example.Api login -o refs.txt
if grep -qF "[findrefs] [$APK] [method] [--class] [com.example.Api] [login] [-o] [refs.txt]" "$ASC_LOG"; then
  ok "asc-query uses an absolute APK path and keeps argument order"
else
  bad "asc-query uses an absolute APK path and keeps argument order" "$(cat "$ASC_LOG")"
fi

: > "$ASC_LOG"
expect_rc "asc-query refuses --gui" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/asc-query.sh" app.apk getclass a.B --gui
[[ ! -s "$ASC_LOG" ]] && ok "asc-query --gui never reaches droidasc" || bad "asc-query --gui never reaches droidasc"

expect_rc "asc-query rejects unknown subcommands" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/asc-query.sh" app.apk export out/
expect_rc "asc-query without arguments is an error" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/asc-query.sh"
expect_rc "asc-query --help succeeds" 0 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/asc-query.sh" --help
expect_rc "asc-query reports a missing APK" 1 \
  run_in_hostile "$WITH_ASC" bash "$SCRIPTS/asc-query.sh" missing.apk getmanifest

# --- S3: pinned install --------------------------------------------------

REQ="$SCRIPTS/droidasc-requirements.txt"
if grep -qE '^droidasc==[0-9][0-9A-Za-z.]*[[:space:]]*\\$' "$REQ"; then ok "S3 droidasc is pinned to an exact version"; else bad "S3 droidasc is pinned to an exact version"; fi
unhashed=$(awk '/^[A-Za-z0-9_.-]+==/ { if (name != "" && !hashed) print name; name = $1; hashed = 0 } /--hash=sha256:/ { hashed = 1 } END { if (name != "" && !hashed) print name }' "$REQ")
if [[ -z "$unhashed" ]]; then ok "S3 every requirement carries hashes"; else bad "S3 every requirement carries hashes" "$unhashed"; fi
if grep -nE 'install .*--upgrade|install +droidasc' "$SCRIPTS/install-dep.sh" "$SCRIPTS/install-dep.ps1" | grep -v '^[^:]*:[0-9]*: *#' >/dev/null; then
  bad "S3 install-dep never runs an unpinned or --upgrade install"
else
  ok "S3 install-dep never runs an unpinned or --upgrade install"
fi
for f in install-dep.sh install-dep.ps1; do
  if grep -q -- '--require-hashes' "$SCRIPTS/$f"; then ok "S3 $f installs with --require-hashes"; else bad "S3 $f installs with --require-hashes"; fi
done

# --- Syntax --------------------------------------------------------------

for f in check-deps.sh install-dep.sh decompile.sh asc-query.sh; do
  if bash -n "$SCRIPTS/$f" 2>/dev/null; then ok "bash -n $f"; else bad "bash -n $f"; fi
done

echo
echo "passed: $pass, failed: $fail"
[[ "$fail" -eq 0 ]]
