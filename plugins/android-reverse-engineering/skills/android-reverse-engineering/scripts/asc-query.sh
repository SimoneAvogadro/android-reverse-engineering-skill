#!/usr/bin/env bash
# asc-query.sh — On-demand queries on an APK using ASC (droidasc)
# Decompile one class, decode the manifest, list classes or search
# cross-references without unpacking or decompiling the whole APK.
# ASC is an optional dependency: install it with `install-dep.sh asc`.
set -euo pipefail

usage() {
  cat <<EOF
Usage: asc-query.sh <apk_file> <subcommand> [args...]

Subcommands (arguments after the subcommand are passed to droidasc):
  getclass <class_name> [-o output.java]
      Decompile a single class and print it.
      Example: asc-query.sh app.apk getclass com.example.MainActivity

  findrefs <string|type|method|field|extends|impl> <target> [-o output.txt]
      Find cross-references across all DEX entries.
      Example: asc-query.sh app.apk findrefs string "https://api"
      Example: asc-query.sh app.apk findrefs method --class com.example.Api login
      Example: asc-query.sh app.apk findrefs extends androidx.lifecycle.ViewModel

  listclass [--prefix <prefix>] [-o output.txt]
      List class descriptors across all DEX entries.
      Example: asc-query.sh app.apk listclass --prefix com.example

  getmanifest [-o AndroidManifest.xml]
      Decode AndroidManifest.xml straight from the APK.
      Example: asc-query.sh app.apk getmanifest

Requires the droidasc command (optional dependency): install-dep.sh asc
EOF
}

if [[ $# -ge 1 && ( "$1" == "-h" || "$1" == "--help" ) ]]; then
  usage
  exit 0
fi

if [[ $# -lt 2 ]]; then
  usage >&2
  exit 1
fi

APK_FILE="$1"
SUBCOMMAND="$2"
shift 2

if [[ ! -f "$APK_FILE" ]]; then
  echo "Error: File not found: $APK_FILE" >&2
  exit 1
fi

case "$SUBCOMMAND" in
  getclass|listclass|getmanifest|findrefs) ;;
  *)
    echo "Error: Unknown subcommand '$SUBCOMMAND'." >&2
    usage >&2
    exit 1
    ;;
esac

# droidasc switches to its GUI (a detached `python -m droidasc` process) as
# soon as --gui appears anywhere on the command line. Never from this helper.
for arg in "$@"; do
  case "$arg" in
    --gui|--gui-foreground)
      echo "Error: '$arg' is not allowed here (it would launch the droidasc GUI)." >&2
      exit 1
      ;;
  esac
done

# Only the installed `droidasc` console script is accepted. `python -m droidasc`
# is deliberately not used: with -m Python puts the current directory first on
# sys.path, so a droidasc/ folder planted in the working directory would run.
if ! ASC_BIN=$(command -v droidasc 2>/dev/null); then
  echo "Error: ASC (droidasc) is not installed or not in PATH." >&2
  echo "Run: install-dep.sh asc" >&2
  exit 1
fi

# Absolute path, so a file name starting with '-' is never read as an option.
APK_ABS="$(cd "$(dirname -- "$APK_FILE")" && pwd -P)/$(basename -- "$APK_FILE")"

exec "$ASC_BIN" "$SUBCOMMAND" "$APK_ABS" "$@"
