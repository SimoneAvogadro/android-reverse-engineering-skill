#!/usr/bin/env bash
# t_fingerprint.sh -- fingerprint.sh on synthetic APKs (zip files built here, no real app):
# React Native is detected from the current native library names (libreactnative.so,
# libhermesvm.so) as well as the older ones (libreactnativejni.so, libhermes.so); the
# bundle at assets/index.android.bundle is reported as Hermes bytecode with its version
# (magic c6 1f bc 03 c1 03 19 1f + little-endian uint32) or as plain JavaScript, and the
# recommendation follows it; an app without React Native prints no bundle line.
# requires: S/android-reverse-engineering/scripts/fingerprint.sh
# requires: cmd: command -v python3 >/dev/null
set -uo pipefail
. "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
export LC_ALL=C

FP=$S/android-reverse-engineering/scripts/fingerprint.sh
command -v unzip >/dev/null 2>&1 || skip "unzip is needed by fingerprint.sh"
mktemp_dir tmp

# mkapk <file> <entry>=<content-kind>...: kinds are empty, js, hbc<version>
mkapk() {
  python3 - "$@" <<'EOF'
import struct, sys, zipfile
out, entries = sys.argv[1], sys.argv[2:]
with zipfile.ZipFile(out, "w") as z:
    z.writestr("AndroidManifest.xml", b"\0")
    for e in entries:
        name, kind = e.split("=", 1)
        if kind.startswith("hbc"):
            data = bytes.fromhex("c61fbc03c103191f") + struct.pack("<I", int(kind[3:])) + b"\0" * 64
        elif kind == "js":
            data = b"var __BUNDLE_START_TIME__=this.nativePerformanceNow?nativePerformanceNow():Date.now();"
        else:
            data = b""
        z.writestr(name, data)
EOF
}
fp() { run_bash "$FP" "$1" 2>&1; }
line() { printf '%s\n' "$2" | grep -E "^$1" | head -1; }

# ---- current native library names, no bundle in the APK ------------------------------------
mkapk "$tmp/modern.apk" lib/arm64-v8a/libreactnative.so=empty lib/arm64-v8a/libhermesvm.so=empty
out=$(fp "$tmp/modern.apk"); rc=$?
assert_eq 0 "$rc" "modern libs: rc 0"
assert_eq "Framework:        React Native" "$(line Framework "$out")" "modern libs: React Native"
assert_eq "  Rationale:      libhermesvm.so libreactnative.so" "$(line '  Rationale' "$out")" "modern libs: rationale"
case "$(line 'JS bundle' "$out")" in "JS bundle:        not found at assets/index.android.bundle"*) pass_check "no bundle" ;;
  *) fail_check "no bundle: $(line 'JS bundle' "$out")" ;; esac

# ---- older library names still detected ----------------------------------------------------
mkapk "$tmp/old.apk" lib/armeabi-v7a/libreactnativejni.so=empty lib/armeabi-v7a/libhermes.so=empty
out=$(fp "$tmp/old.apk")
assert_eq "  Rationale:      libhermes.so libreactnativejni.so" "$(line '  Rationale' "$out")" "older libs: rationale"

# ---- Hermes bytecode bundle: version read from the header ----------------------------------
mkapk "$tmp/hbc.apk" lib/arm64-v8a/libreactnative.so=empty assets/index.android.bundle=hbc98
out=$(fp "$tmp/hbc.apk")
assert_eq "JS bundle:        Hermes bytecode (HBC version 98), assets/index.android.bundle" "$(line 'JS bundle' "$out")" "hbc 98"
case "$out" in *"Hermes bytecode v98: disassemble"*) pass_check "hbc advice" ;; *) fail_check "hbc advice missing" ;; esac
mkapk "$tmp/hbc2.apk" assets/index.android.bundle=hbc300
assert_eq "JS bundle:        Hermes bytecode (HBC version 300), assets/index.android.bundle" "$(line 'JS bundle' "$(fp "$tmp/hbc2.apk")")" "hbc version above one byte"

# ---- plain JavaScript bundle ---------------------------------------------------------------
mkapk "$tmp/js.apk" assets/index.android.bundle=js
out=$(fp "$tmp/js.apk")
assert_eq "JS bundle:        plain JavaScript, assets/index.android.bundle" "$(line 'JS bundle' "$out")" "plain js"
case "$out" in *"plain JS: js-beautify"*) pass_check "js advice" ;; *) fail_check "js advice missing" ;; esac

# ---- not React Native: no bundle line ------------------------------------------------------
mkapk "$tmp/native.apk" lib/arm64-v8a/libfoo.so=empty
out=$(fp "$tmp/native.apk")
assert_eq "" "$(line 'JS bundle' "$out")" "native app: no bundle line"

t_done
