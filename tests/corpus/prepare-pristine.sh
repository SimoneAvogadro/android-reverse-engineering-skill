#!/usr/bin/env bash
# prepare-pristine.sh -- fresh (pristine) apktool decodes of the corpus originals into
# $ARE_PRISTINE/<app> (DESIGN 9.2 "Ground truth", Q4): the <app>-decoded dirs of test_apks
# were neutralized in place, so the ground-truth gates (groundtruth.sh, marker-verify.sh)
# run on these decodes instead. Not a test (run.sh skips it): run it once, 10-20 min.
# Usage: tests/corpus/prepare-pristine.sh [<app>...]     (default: all 9 apps; an existing
#        $ARE_PRISTINE/<app> is kept: remove it to decode again)
# Decoder: decode-apk.sh of the plugin under test (APKEditor merge for split bundles).
# Sources: field 2 of the local corpus map ($ARE_CORPUS_MAP, see tests/README.md).
# Exit: 0 all requested decodes exist, 1 a decode failed or a source is missing.
set -uo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"

[ -f "$ARE_CORPUS_MAP" ] || { echo "corpus map not found: $ARE_CORPUS_MAP (see tests/README.md)" >&2; exit 1; }
src() { # src <app>: the source APK / bundle of that corpus key
  _f=$(corpus_map "$1" 2)
  [ -n "$_f" ] || return 1
  printf '%s\n' "$_f"
}
[ $# -gt 0 ] || set -- app1 app2 app3 app4 app5 app7 app8 app6 app9
mkdir -p "$ARE_PRISTINE" || { echo "cannot create $ARE_PRISTINE" >&2; exit 1; }
rc=0
for a in "$@"; do
  f=$(src "$a") || { echo "FAIL $a: unknown app" >&2; rc=1; continue; }
  if [ -d "$ARE_PRISTINE/$a" ]; then echo "SKIP $a (exists)"; continue; fi
  if [ ! -f "$f" ]; then echo "FAIL $a: source not found: $f" >&2; rc=1; continue; fi
  echo "START $a"
  if bash "$NS/decode-apk.sh" "$f" -o "$ARE_PRISTINE/$a" >"$ARE_PRISTINE/$a.log" 2>&1; then echo "DONE $a"
  else echo "FAIL $a (see $ARE_PRISTINE/$a.log)" >&2; rc=1; fi
done
exit "$rc"
