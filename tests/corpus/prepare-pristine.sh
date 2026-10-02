#!/usr/bin/env bash
# prepare-pristine.sh -- fresh (pristine) apktool decodes of the corpus originals into
# $ARE_PRISTINE/<app> (DESIGN 9.2 "Ground truth", Q4): the <app>-decoded dirs of test_apks
# were neutralized in place, so the ground-truth gates (groundtruth.sh, marker-verify.sh)
# run on these decodes instead. Not a test (run.sh skips it): run it once, 10-20 min.
# Usage: tests/corpus/prepare-pristine.sh [<app>...]     (default: all 9 apps; an existing
#        $ARE_PRISTINE/<app> is kept: remove it to decode again)
# Decoder: decode-apk.sh of the plugin under test (APKEditor merge for split bundles).
# Sources (explicit table; T = $ARE_CORPUS):
#   app1      T/app1.xapk
#   app2        T/app2.xapk
#   app3  T/app3.xapk
#   app4  T/app4.xapk   (full-width colon)
#   app5   T/app5.xapk
#   app7      T/app7.apk
#   app8       T/app8.xapk
#   app6   <home>/local/app6.apk  (test_apks only has the neutralized APK)
#   app9   <home>/local/app9.xapk
# Exit: 0 all requested decodes exist, 1 a decode failed or a source is missing.
set -uo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"

T=$ARE_CORPUS
HOMEP=$(dirname "$ARE_WORKSPACE")
src() {
  case "$1" in
    app1)     echo "$T/app1.xapk" ;;
    app2)       echo "$T/app2.xapk" ;;
    app3) echo "$T/app3.xapk" ;;
    app4) echo "$T/app4.xapk" ;;
    app5)  echo "$T/app5.xapk" ;;
    app7)     echo "$T/app7.apk" ;;
    app8)      echo "$T/app8.xapk" ;;
    app6)  echo "$HOMEP/local/app6.apk" ;;
    app9)  echo "$HOMEP/local/app9.xapk" ;;
    *) return 1 ;;
  esac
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
