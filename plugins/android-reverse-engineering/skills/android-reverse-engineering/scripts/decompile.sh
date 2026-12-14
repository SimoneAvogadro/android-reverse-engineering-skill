#!/usr/bin/env bash
# decompile.sh — Decompile APK/JAR/AAR using jadx, fernflower, or both
set -euo pipefail

# Ensure user-local bin is in PATH (install-dep.sh installs tools there)
if [[ -d "$HOME/.local/bin" ]] && [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

usage() {
  cat <<EOF
Usage: decompile.sh [OPTIONS] <file>

Decompile an Android APK, XAPK/APKS/APKM bundle, JAR, or AAR file.

Arguments:
  <file>            Path to the .apk, .xapk, .apks, .apkm, .jar, or .aar file

Options:
  -o, --output DIR  Output directory (default: <filename>-decompiled)
  -c, --class CLASS Decompile only this class (requires --engine asc)
  --deobf           Enable deobfuscation of names
  --no-res          Skip resource decoding (faster, code-only)
  --engine ENGINE   Decompiler engine: jadx, fernflower, asc, or both (default: jadx)
  --timeout SECS    Stop each decompiler run after SECS seconds (0 = no timeout).
                    Default: no timeout for jadx; 900 for Fernflower/Vineflower
                    (or FERNFLOWER_TIMEOUT_SECONDS). Needs the 'timeout' command
                    ('gtimeout' on macOS, from coreutils); without it runs are not limited.
  --threads N       Number of decompiler threads (passed as -j N to jadx)
  --heap SIZE       JVM max heap, e.g. 4g or 8g (-Xmx). Default: 4g for inputs over
                    30 MB and 6g over 100 MB, the decompiler's own default otherwise;
                    never changed when JADX_OPTS / JAVA_OPTS already set a heap size.
  -h, --help        Show this help message

Engines:
  jadx        Use jadx (default). Handles APK/JAR/AAR natively, decodes resources.
  fernflower  Use Fernflower/Vineflower. Better on complex Java, lambdas, generics.
              For APK files, requires dex2jar as intermediate step.
              For AAR files, extracts classes.jar directly (no dex2jar needed).
  asc         Single-class mode only: decompile one class with ASC (droidasc)
              without unpacking the APK. Requires --class and an .apk input.
              Writes <output>/sources/<package path>/<Class>.java. It does not
              produce a full source tree: use jadx for that, and asc-query.sh
              for on-demand queries (manifest, class list, cross-references).
  both        Run both jadx and fernflower side by side for comparison.
              jadx output  → <output>/jadx/
              fernflower   → <output>/fernflower/

Environment:
  FERNFLOWER_JAR_PATH         Path to fernflower.jar or vineflower.jar
  FERNFLOWER_TIMEOUT_SECONDS  Fernflower/Vineflower timeout when --timeout is not
                              given (default: 900; 0 = no timeout)
  JADX_OPTS, JAVA_OPTS        Passed on to jadx unchanged (--heap is appended to JADX_OPTS)

Examples:
  decompile.sh app-release.apk
  decompile.sh --engine asc --class com.example.MainActivity app-release.apk
  decompile.sh app-bundle.xapk
  decompile.sh app-bundle.apks
  decompile.sh app-bundle.apkm
  decompile.sh --engine both --deobf app-release.apk
  decompile.sh --engine fernflower library.jar
EOF
  exit 0
}

# --- Parse arguments ---
OUTPUT_DIR=""
DEOBF=false
NO_RES=false
ENGINE="jadx"
TARGET_CLASS=""
INPUT_FILE=""
TIMEOUT=""
THREADS=""
HEAP_SIZE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--output)   OUTPUT_DIR="$2"; shift 2 ;;
    -c|--class)    TARGET_CLASS="$2"; shift 2 ;;
    --deobf)       DEOBF=true; shift ;;
    --no-res)      NO_RES=true; shift ;;
    --engine)      ENGINE="$2"; shift 2 ;;
    --timeout)     TIMEOUT="$2"; shift 2 ;;
    --threads)     THREADS="$2"; shift 2 ;;
    --heap)        HEAP_SIZE="$2"; shift 2 ;;
    -h|--help)     usage ;;
    -*)            echo "Error: Unknown option $1" >&2; usage ;;
    *)             INPUT_FILE="$1"; shift ;;
  esac
done

# --- Validate input ---
if [[ -z "$INPUT_FILE" ]]; then
  echo "Error: No input file specified." >&2
  usage
fi

if [[ ! -f "$INPUT_FILE" ]]; then
  echo "Error: File not found: $INPUT_FILE" >&2
  exit 1
fi

ext="${INPUT_FILE##*.}"
ext_lower=$(echo "$ext" | tr '[:upper:]' '[:lower:]')
case "$ext_lower" in
  apk|xapk|apks|apkm|jar|aar) ;;
  *)
    echo "Error: Unsupported file type '.$ext'. Expected .apk, .xapk, .apks, .apkm, .jar, or .aar" >&2
    exit 1
    ;;
esac

if [[ -n "$TIMEOUT" ]] && [[ ! "$TIMEOUT" =~ ^[0-9]+$ ]]; then
  echo "Error: --timeout expects a whole number of seconds (0 = no timeout), got '$TIMEOUT'." >&2
  exit 1
fi
if [[ -n "$THREADS" ]] && [[ ! "$THREADS" =~ ^[1-9][0-9]*$ ]]; then
  echo "Error: --threads expects a positive whole number, got '$THREADS'." >&2
  exit 1
fi
if [[ -n "$HEAP_SIZE" ]] && [[ ! "$HEAP_SIZE" =~ ^[1-9][0-9]*[kKmMgG]$ ]]; then
  echo "Error: --heap expects a JVM size such as 4g or 2048m, got '$HEAP_SIZE'." >&2
  exit 1
fi

case "$ENGINE" in
  jadx|fernflower|asc|both) ;;
  *)
    echo "Error: Unknown engine '$ENGINE'. Use jadx, fernflower, asc, or both." >&2
    exit 1
    ;;
esac

# --- Normalize and validate a class name for ASC single-class mode ---
# Accepts dotted (com.example.Foo), slashed (com/example/Foo) or descriptor
# (Lcom/example/Foo;) form and prints the slash form (com/example/Foo).
# The name becomes a file path under sources/ and an argument to droidasc, and
# it may be copied from APK-controlled data (class lists), so it is checked
# against a whitelist: no empty or ".." segments, no absolute paths.
asc_normalize_class() {
  local name="$1"
  # Strip the descriptor wrapper only when the name really is a descriptor:
  # "Login" must stay "Login", "LLib/Foo;" must become "Lib/Foo".
  if [[ "$name" == L*\; ]]; then
    name="${name#L}"
    name="${name%;}"
  fi
  name="${name//.//}"
  local class_re='^[A-Za-z0-9_$-]+(/[A-Za-z0-9_$-]+)*$'
  if [[ ! "$name" =~ $class_re ]]; then
    return 1
  fi
  printf '%s\n' "$name"
}

if [[ "$ENGINE" == "asc" ]]; then
  if [[ -z "$TARGET_CLASS" ]]; then
    echo "Error: --engine asc only supports single-class mode: add --class <ClassName>." >&2
    echo "       For a full decompile use --engine jadx (the default)." >&2
    echo "       For on-demand queries (manifest, class list, cross-references) use asc-query.sh." >&2
    exit 1
  fi
  if [[ "$ext_lower" != "apk" ]]; then
    echo "Error: --engine asc works on .apk files only (got .$ext_lower)." >&2
    exit 1
  fi
  if ! asc_normalize_class "$TARGET_CLASS" >/dev/null; then
    echo "Error: Invalid class name '$TARGET_CLASS'." >&2
    echo "       Use com.example.Foo, com/example/Foo or Lcom/example/Foo; (letters, digits, _ \$ - only)." >&2
    exit 1
  fi
  if [[ "$DEOBF" == true ]]; then
    echo "Warning: --deobf has no effect with --engine asc." >&2
  fi
  if [[ "$NO_RES" == true ]]; then
    echo "Warning: --no-res has no effect with --engine asc (resources are never decoded)." >&2
  fi
elif [[ -n "$TARGET_CLASS" ]]; then
  echo "Error: --class is only supported with --engine asc (engine is '$ENGINE')." >&2
  exit 1
fi

BASENAME=$(basename "$INPUT_FILE" ".$ext_lower")
INPUT_FILE_ABS=$(realpath "$INPUT_FILE")

if [[ -z "$OUTPUT_DIR" ]]; then
  OUTPUT_DIR="${BASENAME}-decompiled"
fi

# --- JVM heap ---
# --heap always wins. Without it the heap is raised only for large inputs, and
# never when the user already chose one through the environment. Small inputs
# keep the decompiler's own default, which can be higher than a fixed value.
HEAP_EXPLICIT=false
if [[ -n "$HEAP_SIZE" ]]; then
  HEAP_EXPLICIT=true
elif [[ "${JADX_OPTS:-} ${JAVA_OPTS:-} ${JAVA_TOOL_OPTIONS:-} ${JDK_JAVA_OPTIONS:-}" =~ -Xmx|MaxRAMPercentage ]]; then
  echo "JVM heap: taken from the environment (no auto-sizing)"
else
  file_size_bytes=$(stat -c%s "$INPUT_FILE_ABS" 2>/dev/null || stat -f%z "$INPUT_FILE_ABS" 2>/dev/null || echo 0)
  file_size_mb=$((file_size_bytes / 1048576))
  if [[ "$file_size_mb" -gt 100 ]]; then
    HEAP_SIZE="6g"
  elif [[ "$file_size_mb" -gt 30 ]]; then
    HEAP_SIZE="4g"
  fi
  if [[ -n "$HEAP_SIZE" ]]; then
    echo "Auto-sized JVM heap: -Xmx${HEAP_SIZE} (input: ${file_size_mb}MB, override with --heap)"
  fi
fi

# --- Timeouts ---
# jadx runs without a timeout unless --timeout is given. Fernflower/Vineflower
# keeps its own default (FERNFLOWER_TIMEOUT_SECONDS, 900s). `timeout` is not part
# of stock macOS: coreutils installs it as `gtimeout`. Without either, runs are
# not limited.
TIMEOUT_CMD=""
if command -v timeout &>/dev/null; then
  TIMEOUT_CMD="timeout"
elif command -v gtimeout &>/dev/null; then
  TIMEOUT_CMD="gtimeout"
fi
JADX_TIMEOUT="${TIMEOUT:-0}"
if [[ -n "$TIMEOUT" ]]; then
  FF_TIMEOUT="$TIMEOUT"
else
  FF_TIMEOUT="${FERNFLOWER_TIMEOUT_SECONDS:-900}"
  [[ "$FF_TIMEOUT" =~ ^[0-9]+$ ]] || FF_TIMEOUT=0
fi
if [[ -n "$TIMEOUT" ]] && (( TIMEOUT > 0 )) && [[ -z "$TIMEOUT_CMD" ]]; then
  echo "Warning: --timeout ignored: neither 'timeout' nor 'gtimeout' is installed (macOS: brew install coreutils)." >&2
fi

# --- APK bundle handling ---
# XAPK/APKS/APKM are ZIPs containing APKs and optional metadata or OBB files.
# We extract it, find all APKs inside, and decompile each one.
XAPK_EXTRACTED_DIR=""
XAPK_APK_FILES=()
IS_APK_BUNDLE=false
case "$ext_lower" in
  xapk|apks|apkm) IS_APK_BUNDLE=true ;;
esac

if [[ "$IS_APK_BUNDLE" == true ]]; then
  BUNDLE_FORMAT=$(echo "$ext_lower" | tr '[:lower:]' '[:upper:]')
  XAPK_EXTRACTED_DIR=$(mktemp -d "${TMPDIR:-/tmp}/xapk-extract-XXXXXX")
  # Remove the extracted copy on every exit path, including a failed unzip.
  trap 'if [[ -n "$XAPK_EXTRACTED_DIR" ]]; then rm -rf "$XAPK_EXTRACTED_DIR"; fi' EXIT
  echo "=== Extracting $BUNDLE_FORMAT archive ==="
  unzip -qo "$INPUT_FILE_ABS" -d "$XAPK_EXTRACTED_DIR"

  # The archive is untrusted. unzip restores symbolic links stored in it, and
  # a link named manifest.json, *.apk or *.obb would make the steps below read
  # (and copy into the output) a file outside the archive. Drop every link.
  find "$XAPK_EXTRACTED_DIR" -type l -exec rm -f {} +

  # Show manifest.json if present
  if [[ -f "$XAPK_EXTRACTED_DIR/manifest.json" && ! -L "$XAPK_EXTRACTED_DIR/manifest.json" ]]; then
    echo "$BUNDLE_FORMAT manifest found:"
    # Untrusted text: strip control characters (terminal escape sequences).
    LC_ALL=C tr -d '\000-\010\013-\037\177' < "$XAPK_EXTRACTED_DIR/manifest.json"
    echo
  fi

  # Find all APK files inside
  while IFS= read -r -d '' apk_file; do
    XAPK_APK_FILES+=("$apk_file")
  done < <(find "$XAPK_EXTRACTED_DIR" -type f -name "*.apk" -print0 | sort -z)

  if [[ ${#XAPK_APK_FILES[@]} -eq 0 ]]; then
    echo "Error: No APK files found inside $BUNDLE_FORMAT archive." >&2
    rm -rf "$XAPK_EXTRACTED_DIR"
    exit 1
  fi

  echo "Found ${#XAPK_APK_FILES[@]} APK(s) inside $BUNDLE_FORMAT:"
  for f in "${XAPK_APK_FILES[@]}"; do
    echo "  - $(basename "$f")"
  done
  echo
fi

# --- Locate fernflower JAR ---
find_fernflower_jar() {
  if [[ -n "${FERNFLOWER_JAR_PATH:-}" ]] && [[ -f "$FERNFLOWER_JAR_PATH" ]]; then
    echo "$FERNFLOWER_JAR_PATH"
    return
  fi
  # Check common locations
  for candidate in \
    "$HOME/fernflower/build/libs/fernflower.jar" \
    "$HOME/vineflower/build/libs/vineflower.jar" \
    "$HOME/fernflower/fernflower.jar" \
    "$HOME/vineflower/vineflower.jar"; do
    if [[ -f "$candidate" ]]; then
      echo "$candidate"
      return
    fi
  done
  return 1
}

# --- Locate dex2jar ---
find_dex2jar() {
  if command -v d2j-dex2jar &>/dev/null; then
    echo "d2j-dex2jar"
  elif command -v d2j-dex2jar.sh &>/dev/null; then
    echo "d2j-dex2jar.sh"
  else
    return 1
  fi
}

# --- jadx decompilation ---
run_jadx() {
  local out_dir="$1"
  local jadx_status=0
  local count=0

  if ! command -v jadx &>/dev/null; then
    echo "Error: jadx is not installed or not in PATH." >&2
    return 1
  fi

  local args=()
  args+=("-d" "$out_dir")
  [[ "$DEOBF" == true ]] && args+=("--deobf")
  [[ "$NO_RES" == true ]] && args+=("--no-res")
  args+=("--show-bad-code")
  [[ -n "$THREADS" ]] && args+=("-j" "$THREADS")
  args+=("$INPUT_FILE_ABS")

  # --heap is appended to JADX_OPTS (the jadx launcher puts it after its own
  # defaults and after JAVA_OPTS, so it wins). An auto-sized heap is skipped when
  # the launcher sizes the heap from the machine's RAM, which is usually higher.
  local jadx_opts="${JADX_OPTS:-}"
  if [[ -n "$HEAP_SIZE" ]]; then
    if [[ "$HEAP_EXPLICIT" == true ]] || ! grep -q 'MaxRAMPercentage' "$(command -v jadx)" 2>/dev/null; then
      jadx_opts="${jadx_opts:+$jadx_opts }-Xmx${HEAP_SIZE}"
    fi
  fi

  echo "Running: jadx ${args[*]}"
  if (( JADX_TIMEOUT > 0 )) && [[ -n "$TIMEOUT_CMD" ]]; then
    echo "jadx timeout: ${JADX_TIMEOUT}s"
    if JADX_OPTS="$jadx_opts" "$TIMEOUT_CMD" "${JADX_TIMEOUT}s" jadx "${args[@]}"; then
      jadx_status=0
    else
      jadx_status=$?
      [[ $jadx_status -eq 124 ]] && echo "WARNING: jadx timed out after ${JADX_TIMEOUT}s. Partial output may be available." >&2
    fi
  elif JADX_OPTS="$jadx_opts" jadx "${args[@]}"; then
    jadx_status=0
  else
    jadx_status=$?
  fi

  echo "jadx output: $out_dir/sources/"
  if [[ -d "$out_dir/sources" ]]; then
    count=$(find "$out_dir/sources" -name "*.java" | wc -l)
    echo "Java files decompiled by jadx: $count"
  fi

  if [[ $jadx_status -eq 0 ]]; then
    return 0
  fi

  if [[ $count -gt 0 ]]; then
    echo "Warning: jadx exited with status $jadx_status after writing $count Java files; treating this as partial success." >&2
    return 2
  fi

  echo "Error: jadx failed with status $jadx_status and produced no Java output." >&2
  return 1
}

# --- Fernflower decompilation ---
run_fernflower() {
  local out_dir="$1"
  local jar_to_decompile=""
  local converted_jar=""
  local extracted_jar=""
  local intermediate_dir="$out_dir/intermediate"
  local ff_status=0
  local d2j_status=0
  local count=0

  local ff_jar
  if ! ff_jar=$(find_fernflower_jar); then
    echo "Error: Fernflower/Vineflower JAR not found." >&2
    echo "Set FERNFLOWER_JAR_PATH or see references/setup-guide.md" >&2
    return 1
  fi

  mkdir -p "$out_dir"

  # An AAR contains JVM bytecode in classes.jar; only APKs need DEX conversion.
  if [[ "$ext_lower" == "aar" ]]; then
    mkdir -p "$intermediate_dir"
    extracted_jar="$intermediate_dir/classes.jar"
    if ! unzip -p "$INPUT_FILE_ABS" classes.jar > "$extracted_jar"; then
      rm -f "$extracted_jar"
      rmdir "$intermediate_dir" 2>/dev/null || true
      echo "Error: Could not extract classes.jar from AAR $INPUT_FILE_ABS; this engine requires its primary classes.jar." >&2
      return 1
    fi
    jar_to_decompile="$extracted_jar"
  elif [[ "$ext_lower" == "apk" ]]; then
    local d2j
    if ! d2j=$(find_dex2jar); then
      echo "Error: dex2jar is required to use Fernflower on .$ext_lower files." >&2
      echo "Install dex2jar — see references/setup-guide.md" >&2
      return 1
    fi

    echo "Converting $ext_lower to JAR with dex2jar..."
    mkdir -p "$intermediate_dir"
    converted_jar="$intermediate_dir/${BASENAME}-dex2jar.jar"
    if "$d2j" -f -o "$converted_jar" "$INPUT_FILE_ABS" 2>&1; then
      d2j_status=0
    else
      d2j_status=$?
    fi
    if [[ ! -f "$converted_jar" ]]; then
      echo "Error: dex2jar conversion failed with status $d2j_status." >&2
      return 1
    fi
    if [[ $d2j_status -ne 0 ]]; then
      echo "Warning: dex2jar exited with status $d2j_status but produced $converted_jar; continuing." >&2
    fi
    jar_to_decompile="$converted_jar"
  else
    jar_to_decompile="$INPUT_FILE_ABS"
  fi

  # Build fernflower args
  local ff_args=()
  ff_args+=("-dgs=1")   # decompile generic signatures
  ff_args+=("-mpm=60")  # 60s max per method to avoid hangs
  if [[ "$DEOBF" == true ]]; then
    ff_args+=("-ren=1")  # rename obfuscated identifiers
  fi
  ff_args+=("$jar_to_decompile")
  ff_args+=("$out_dir")

  local ff_cmd=(java)
  [[ -n "$HEAP_SIZE" ]] && ff_cmd+=("-Xmx${HEAP_SIZE}")
  ff_cmd+=("-jar" "$ff_jar" "${ff_args[@]}")

  echo "Running: ${ff_cmd[*]}"
  if (( FF_TIMEOUT > 0 )) && [[ -n "$TIMEOUT_CMD" ]]; then
    echo "Fernflower timeout: ${FF_TIMEOUT}s (override with --timeout or FERNFLOWER_TIMEOUT_SECONDS)"
    if "$TIMEOUT_CMD" "${FF_TIMEOUT}s" "${ff_cmd[@]}"; then
      ff_status=0
    else
      ff_status=$?
      [[ $ff_status -eq 124 ]] && echo "WARNING: Fernflower timed out after ${FF_TIMEOUT}s. Partial output may be available." >&2
    fi
  elif "${ff_cmd[@]}"; then
    ff_status=0
  else
    ff_status=$?
  fi

  # Fernflower/Vineflower can output a JAR containing Java or Kotlin sources.
  local result_jar="$out_dir/$(basename "$jar_to_decompile")"
  if [[ -f "$result_jar" ]]; then
    local sources_dir="$out_dir/sources"
    mkdir -p "$sources_dir"
    if unzip -qo "$result_jar" -d "$sources_dir"; then
      rm -f "$result_jar"
    else
      echo "Warning: Fernflower result jar $result_jar could not be extracted; checking for direct folder output." >&2
    fi
  fi

  local sources_dir="$out_dir/sources"
  mkdir -p "$sources_dir"
  count=$(find "$sources_dir" -type f \( -name "*.java" -o -name "*.kt" \) | wc -l)

  # Vineflower may write sources directly into the destination folder tree instead of a result jar.
  if [[ $count -eq 0 ]]; then
    local direct_count=0
    direct_count=$(find "$out_dir" \
      -path "$sources_dir" -prune -o \
      -path "$intermediate_dir" -prune -o \
      -type f \( -name "*.java" -o -name "*.kt" \) -print | wc -l)
    if [[ $direct_count -gt 0 ]]; then
      while IFS= read -r -d '' entry; do
        mv "$entry" "$sources_dir"/
      done < <(find "$out_dir" -mindepth 1 -maxdepth 1 \
        ! -name "sources" \
        ! -name "intermediate" \
        -print0)
      count=$(find "$sources_dir" -type f \( -name "*.java" -o -name "*.kt" \) | wc -l)
    fi
  fi

  # Clean up intermediate bytecode once usable sources are available.
  if [[ $count -gt 0 ]]; then
    echo "Fernflower output: $sources_dir/"
    echo "Java/Kotlin files decompiled by Fernflower: $count"
    if [[ -n "${converted_jar:-}" ]] && [[ -f "${converted_jar:-}" ]]; then
      rm -f "$converted_jar"
    fi
    if [[ -n "$extracted_jar" ]] && [[ -f "$extracted_jar" ]]; then
      rm -f "$extracted_jar"
    fi
    if [[ -d "$intermediate_dir" ]]; then
      rmdir "$intermediate_dir" 2>/dev/null || true
    fi
    if [[ $ff_status -ne 0 ]]; then
      echo "Warning: Fernflower/Vineflower exited with status $ff_status after writing $count Java/Kotlin files; treating this as partial success." >&2
      return 2
    fi
    return 0
  fi

  if [[ -n "$extracted_jar" ]] && [[ -f "$extracted_jar" ]]; then
    echo "Extracted AAR classes.jar kept at $extracted_jar for diagnosis." >&2
  fi
  if [[ -n "${converted_jar:-}" ]] && [[ -f "${converted_jar:-}" ]]; then
    echo "Error: Fernflower/Vineflower produced no Java/Kotlin output. Intermediate dex2jar artifact kept at $converted_jar" >&2
  else
    echo "Error: Fernflower/Vineflower produced no Java/Kotlin output." >&2
  fi

  if [[ $ff_status -ne 0 ]]; then
    if [[ $ff_status -eq 124 ]]; then
      echo "Error: Fernflower/Vineflower exceeded timeout (${FF_TIMEOUT}s)." >&2
    fi
    echo "Error: Fernflower/Vineflower exited with status $ff_status." >&2
  fi
  return 1
}

# --- Locate ASC ---
# Only the installed `droidasc` console script is accepted. `python -m droidasc`
# is deliberately not probed: with -m Python puts the current directory first
# on sys.path, so a droidasc/ folder planted in the working directory (often
# untrusted material in a reverse-engineering session) would be executed.
find_asc() {
  command -v droidasc 2>/dev/null
}

# --- ASC single-class decompilation ---
run_asc() {
  local out_dir="$1"
  local asc_bin
  if ! asc_bin=$(find_asc); then
    echo "Error: ASC (droidasc) is not installed or not in PATH." >&2
    echo "Run: install-dep.sh asc" >&2
    return 1
  fi

  local class_path
  if ! class_path=$(asc_normalize_class "$TARGET_CLASS"); then
    echo "Error: Invalid class name '$TARGET_CLASS'." >&2
    return 1
  fi

  local src_dir="$out_dir/sources"
  local out_file="$src_dir/${class_path}.java"
  local out_parent
  out_parent=$(dirname "$out_file")
  mkdir -p "$src_dir" "$out_parent"

  # The whitelist already rules out traversal; this also covers a pre-existing
  # output tree with symlinks pointing outside sources/.
  local src_real parent_real
  src_real=$(cd "$src_dir" && pwd -P)
  parent_real=$(cd "$out_parent" && pwd -P)
  if [[ "$parent_real" != "$src_real" && "$parent_real" != "$src_real"/* ]] || [[ -L "$out_file" ]]; then
    echo "Error: Refusing to write outside $src_dir: $out_file" >&2
    return 1
  fi

  echo "Running: droidasc getclass L${class_path}; on $INPUT_FILE_ABS"
  # The class is always passed in descriptor form, so it can never be read as
  # an option. droidasc also prints the source to stdout: keep only the file.
  if ! "$asc_bin" getclass -o "$out_file" -- "$INPUT_FILE_ABS" "L${class_path};" >/dev/null; then
    echo "Error: ASC failed to decompile class '$TARGET_CLASS'." >&2
    return 1
  fi
  if [[ ! -s "$out_file" ]]; then
    echo "Error: ASC produced no output for class '$TARGET_CLASS'." >&2
    return 1
  fi

  echo "Class decompiled to: $out_file"
  echo "Note: this is a single class, not a full source tree."
}

# --- Summary helper ---
print_structure() {
  local src_dir="$1"
  local label="$2"
  if [[ -d "$src_dir" ]]; then
    local packages=()
    echo
    echo "Top-level packages ($label):"
    while IFS= read -r pkg; do
      [[ -n "$pkg" ]] && packages+=("$pkg")
    done < <(CDPATH='' cd -- "$src_dir" && find . -mindepth 1 -maxdepth 3 -type d | sed 's#^\./##' | sort)

    local limit=${#packages[@]}
    if (( limit > 20 )); then
      limit=20
    fi

    if (( limit == 0 )); then
      echo "(none)"
      return
    fi

    local i=0
    while (( i < limit )); do
      echo "${packages[$i]}"
      ((i += 1))
    done
  fi
}

# --- Decompile a single file with the selected engine ---
decompile_single() {
  local file_abs="$1"
  local out_dir="$2"
  local label="$3"

  # Temporarily override INPUT_FILE_ABS for run_jadx/run_fernflower
  local saved_input="$INPUT_FILE_ABS"
  local saved_ext="$ext_lower"
  INPUT_FILE_ABS="$file_abs"
  ext_lower="${file_abs##*.}"
  ext_lower=$(echo "$ext_lower" | tr '[:upper:]' '[:lower:]')

  if [[ -n "$label" ]]; then
    echo "=== Decompiling $label (engine: $ENGINE) ==="
  fi

  case "$ENGINE" in
    jadx)
      local jadx_status=0
      if run_jadx "$out_dir"; then
        jadx_status=0
      else
        jadx_status=$?
      fi
      print_structure "$out_dir/sources" "jadx"
      if [[ $jadx_status -eq 1 ]]; then
        return 1
      fi
      if [[ $jadx_status -eq 2 ]]; then
        echo "jadx completed with warnings but produced usable output."
      fi
      ;;
    fernflower)
      local ff_status=0
      if run_fernflower "$out_dir"; then
        ff_status=0
      else
        ff_status=$?
      fi
      print_structure "$out_dir/sources" "fernflower"
      if [[ $ff_status -eq 1 ]]; then
        return 1
      fi
      if [[ $ff_status -eq 2 ]]; then
        echo "Fernflower completed with warnings but produced usable output."
      fi
      ;;
    asc)
      if ! run_asc "$out_dir"; then
        return 1
      fi
      ;;
    both)
      local jadx_status=0
      local ff_status=0
      echo "--- Pass 1: jadx ---"
      if run_jadx "$out_dir/jadx"; then
        jadx_status=0
      else
        jadx_status=$?
      fi
      if [[ $jadx_status -eq 1 ]]; then
        return 1
      fi
      if [[ $jadx_status -eq 2 ]]; then
        echo "Continuing to Fernflower because jadx produced usable output despite warnings."
      fi
      echo
      echo "--- Pass 2: Fernflower ---"
      if run_fernflower "$out_dir/fernflower"; then
        ff_status=0
      else
        ff_status=$?
      fi
      if [[ $ff_status -eq 1 ]]; then
        return 1
      fi
      if [[ $ff_status -eq 2 ]]; then
        echo "Continuing with Fernflower output because it produced usable sources despite warnings."
      fi

      print_structure "$out_dir/jadx/sources" "jadx"
      print_structure "$out_dir/fernflower/sources" "fernflower"

      echo
      echo "=== Comparison ==="
      local jadx_count=0 ff_count=0
      if [[ -d "$out_dir/jadx/sources" ]]; then
        jadx_count=$(find "$out_dir/jadx/sources" -name "*.java" | wc -l)
      fi
      if [[ -d "$out_dir/fernflower/sources" ]]; then
        ff_count=$(find "$out_dir/fernflower/sources" -type f \( -name "*.java" -o -name "*.kt" \) | wc -l)
      fi
      echo "jadx:        $jadx_count Java files"
      echo "Fernflower:  $ff_count Java/Kotlin files"

      if [[ -d "$out_dir/jadx/sources" ]]; then
        local jadx_error_files
        local jadx_errors
        jadx_error_files=$(grep -rl 'JADX WARNING\|JADX WARN\|JADX ERROR\|Code decompiled incorrectly' "$out_dir/jadx/sources" 2>/dev/null || true)
        if [[ -n "$jadx_error_files" ]]; then
          jadx_errors=$(printf '%s\n' "$jadx_error_files" | wc -l)
        else
          jadx_errors=0
        fi
        echo "jadx files with warnings/errors: $jadx_errors"
      fi
      echo
      echo "Tip: compare specific classes between jadx/ and fernflower/ to pick the better output."
      ;;
  esac

  INPUT_FILE_ABS="$saved_input"
  ext_lower="$saved_ext"
}

# --- Run ---
echo "=== Decompiling $INPUT_FILE (engine: $ENGINE) ==="
echo "Output directory: $OUTPUT_DIR"
echo

if [[ "$IS_APK_BUNDLE" == true ]]; then
  # Decompile each APK found inside the bundle.
  mkdir -p "$OUTPUT_DIR"

  # Copy XAPK manifest for reference
  if [[ -f "$XAPK_EXTRACTED_DIR/manifest.json" && ! -L "$XAPK_EXTRACTED_DIR/manifest.json" ]]; then
    cp "$XAPK_EXTRACTED_DIR/manifest.json" "$OUTPUT_DIR/xapk-manifest.json"
  fi

  # Copy OBB file list for reference
  obb_files=()
  while IFS= read -r -d '' obb; do
    obb_files+=("$obb")
  done < <(find "$XAPK_EXTRACTED_DIR" -type f -name "*.obb" -print0 2>/dev/null)
  if [[ ${#obb_files[@]} -gt 0 ]]; then
    echo "OBB files found (not decompiled, data-only):"
    for obb in "${obb_files[@]}"; do
      echo "  - $(basename "$obb") ($(du -h "$obb" | cut -f1))"
    done
    echo
  fi

  skipped_splits=()
  failed_apks=()
  for apk_file in "${XAPK_APK_FILES[@]}"; do
    apk_name=$(basename "$apk_file" .apk)
    # Config splits (ABI / density / language) carry no DEX; jadx fails on
    # them with "No classes for decompile!", which under `set -e` would abort
    # the loop and skip every remaining APK.
    # grep -c (not -q) reads all input, so unzip never hits SIGPIPE under pipefail.
    dex_count=$(unzip -Z1 "$apk_file" 2>/dev/null | grep -cE '^classes[0-9]*\.dex$' || true)
    if [[ "${dex_count:-0}" -eq 0 ]]; then
      skipped_splits+=("$apk_name.apk")
      continue
    fi
    echo
    echo "======================================================"
    if ! decompile_single "$apk_file" "$OUTPUT_DIR/$apk_name" "$apk_name.apk"; then
      echo "WARNING: Failed to decompile $apk_name.apk, continuing with remaining APKs..." >&2
      failed_apks+=("$apk_name.apk")
    fi
  done

  if [[ ${#skipped_splits[@]} -gt 0 ]]; then
    echo
    echo "Skipped split APKs without DEX code (resource/ABI only — native .so files, if any, live here):"
    for s in "${skipped_splits[@]}"; do echo "  - $s"; done
  fi

  # Cleanup extracted XAPK
  rm -rf "$XAPK_EXTRACTED_DIR"
  trap - EXIT

  echo
  if [[ ${#failed_apks[@]} -gt 0 ]]; then
    echo "=== $BUNDLE_FORMAT decompilation finished with errors ==="
  else
    echo "=== $BUNDLE_FORMAT decompilation complete ==="
  fi
  echo "Subdirectories in $OUTPUT_DIR/:"
  ls -1 "$OUTPUT_DIR/"

  # One failed APK does not stop the others, but the run is not a success.
  if [[ ${#failed_apks[@]} -gt 0 ]]; then
    echo "Error: ${#failed_apks[@]} APK(s) of the bundle could not be decompiled:" >&2
    for f in "${failed_apks[@]}"; do echo "  - $f" >&2; done
    exit 1
  fi
else
  decompile_single "$INPUT_FILE_ABS" "$OUTPUT_DIR" ""

  # --- Split/bundled APK detection ---
  # Some APKs are bundles: the outer APK contains base.apk + split_config.*.apk
  # inside the resources directory. jadx will decompile the thin outer wrapper
  # and produce very few Java files. Detect this and re-decompile base.apk.
  sources_dir="$OUTPUT_DIR/sources"
  resources_dir="$OUTPUT_DIR/resources"
  if [[ -d "$sources_dir" && -d "$resources_dir" ]]; then
    java_count=$(find "$sources_dir" -name "*.java" -type f 2>/dev/null | wc -l)
    base_apk=$(find "$resources_dir" -maxdepth 1 -name "base.apk" -type f 2>/dev/null | head -1)
    inner_apk_count=$(find "$resources_dir" -maxdepth 1 -name "*.apk" -type f 2>/dev/null | wc -l)

    if [[ "$java_count" -le 10 && -n "$base_apk" ]]; then
      echo
      echo "=== Split/bundled APK detected ==="
      echo "Outer APK produced only $java_count Java file(s) but contains $inner_apk_count inner APK(s):"
      find "$resources_dir" -maxdepth 1 -name "*.apk" -type f -exec basename {} \; | while read -r f; do echo "  - $f"; done
      echo
      echo "Decompiling base.apk (contains the actual app code)..."
      decompile_single "$base_apk" "$OUTPUT_DIR/base" "base.apk"

      # Decompile non-config split APKs
      while IFS= read -r -d '' split_apk; do
        split_name=$(basename "$split_apk" .apk)
        case "$split_name" in
          base|split_config.*) continue ;;
        esac
        echo
        echo "Decompiling $split_name.apk..."
        decompile_single "$split_apk" "$OUTPUT_DIR/$split_name" "$split_name.apk"
      done < <(find "$resources_dir" -maxdepth 1 -name "*.apk" -type f -print0 2>/dev/null)

      # Report skipped config splits
      config_splits=$(find "$resources_dir" -maxdepth 1 -name "split_config.*.apk" -type f 2>/dev/null)
      if [[ -n "$config_splits" ]]; then
        echo
        echo "Skipped config splits (resource/ABI only):"
        echo "$config_splits" | while read -r f; do echo "  - $(basename "$f")"; done
      fi

      echo
      echo "Main decompiled source is in: $OUTPUT_DIR/base/sources/"
    fi
  fi

  echo
  echo "=== Decompilation complete ==="
fi
