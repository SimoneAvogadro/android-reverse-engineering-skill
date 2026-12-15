#!/usr/bin/env bash
# find-golden.sh -- goldens of the new audit (DESIGN 9.2 golden/find): find-trackers.sh and
# find-ads.sh --tsv on every pristine apktool decode ($ARE_PRISTINE/<app>) must equal
# tests/golden/find/<app>.<tool>.tsv, committed with the engine (DESIGN 10, commit 8), so
# that any change of the audit's verdicts, evidence or calls is a visible diff. The --tsv
# rows carry no input path (paths are relative to the input), so no normalization is needed.
# A golden whose rows would name an app's own code (its package is in the file paths) is not
# versioned: it lives in $ARE_GOLD/find-local/<app>.<tool>.tsv, which wins over the repo
# copy; where neither exists, that check is skipped with a note.
# ARE_UPDATE_EXPECTED=1 rewrites the goldens where they are (review the diff before committing).
# An app without a pristine decode is skipped with a note; none at all -> SKIP.
# requires: NS/sdk-audit.sh S/tracker-analysis/scripts/find-trackers.sh S/ad-analysis/scripts/find-ads.sh
# requires: cmd: have_jq16
set -uo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
export LC_ALL=C

GD=$TESTS_DIR/golden/find
GL=$ARE_GOLD/find-local
FT=$S/tracker-analysis/scripts/find-trackers.sh
FA=$S/ad-analysis/scripts/find-ads.sh
mktemp_dir tmp
[ "${ARE_UPDATE_EXPECTED:-0}" = 1 ] && mkdir -p "$GD"
n=0
for a in app1 app2 app3 app4 app5 app6 app7 app8 app9; do
  d=$ARE_PRISTINE/$a
  if [ ! -d "$d" ]; then echo "note: no pristine decode for $a"; continue; fi
  for tool in "$FT" "$FA"; do
    tn=$(basename "$tool" .sh)
    run_bash "$tool" "$d" --tsv >"$tmp/$a.$tn.tsv" 2>"$tmp/$a.$tn.err"
    assert_eq 0 "$?" "$a $tn --tsv: rc 0"
    n=$((n + 1))
    g=$GD/$a.$tn.tsv
    [ -f "$GL/$a.$tn.tsv" ] && g=$GL/$a.$tn.tsv
    if [ "${ARE_UPDATE_EXPECTED:-0}" = 1 ]; then cp "$tmp/$a.$tn.tsv" "$g"; continue; fi
    if [ -f "$g" ]; then assert_files_eq "$g" "$tmp/$a.$tn.tsv" "$a $tn --tsv == ${g#"$TESTS_DIR/"}"
    else echo "note: no golden for $a $tn (neither golden/find nor $GL): not compared"; fi
  done
done
[ "$n" -gt 0 ] || skip "no pristine decode (ARE_PRISTINE=$ARE_PRISTINE)"
t_done
