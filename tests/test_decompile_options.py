"""--timeout / --threads / --heap of decompile.sh, and bundles with a failing APK.

Offline: `jadx`, `java` and `timeout` are fakes that record how they were
called. Covers the defaults that must not change for existing users: jadx has
no timeout, Fernflower keeps FERNFLOWER_TIMEOUT_SECONDS (900s), the heap of a
small input and the user's JAVA_OPTS / JADX_OPTS are left alone, and a machine
without the `timeout` command (stock macOS) still decompiles.

Run: python3 -m unittest discover -s tests -p test_decompile_options.py -v
Requires Bash and unzip.
"""

import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import zipfile


SCRIPT = (Path(__file__).resolve().parents[1]
          / "plugins/android-reverse-engineering/skills/android-reverse-engineering/scripts/decompile.sh")

# Fails on an APK that holds a `fail.marker` entry, like a real decompiler error.
JADX = r'''#!/usr/bin/env bash
set -eu
{
  echo "jadx-args: $*"
  echo "jadx-JADX_OPTS: ${JADX_OPTS-<unset>}"
  echo "jadx-JAVA_OPTS: ${JAVA_OPTS-<unset>}"
} >> "$CALL_LOG"
out=""
while [[ $# -gt 1 ]]; do
  case "$1" in
    -d) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if unzip -Z1 "$1" 2>/dev/null | grep -qx 'fail.marker'; then
  echo "ERROR - fake jadx failure" >&2
  exit 1
fi
mkdir -p "$out/sources/smoke"
echo "class Mock {}" > "$out/sources/smoke/Mock.java"
'''

JAVA = r'''#!/usr/bin/env bash
set -eu
echo "java-args: $*" >> "$CALL_LOG"
out="${!#}"
mkdir -p "$out/smoke"
echo "class Mock {}" > "$out/smoke/Mock.java"
'''

TIMEOUT = r'''#!/usr/bin/env bash
echo "timeout-args: $1 $2" >> "$CALL_LOG"
shift
exec "$@"
'''

# A jadx launcher that sizes the heap from the machine's RAM, as recent jadx does.
JADX_RAM_SIZED = JADX.replace("set -eu\n", "set -eu\n# DEFAULT_JVM_OPTS: -XX:MaxRAMPercentage=70.0\n", 1)


def archive_bytes(entries):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as archive:
        for name, content in entries.items():
            archive.writestr(name, content)
    return buf.getvalue()


@unittest.skipUnless(shutil.which("bash") and shutil.which("unzip"), "Bash and unzip are required")
class DecompileOptionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="decompile options ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.tools = self.root / "bin"
        self.tools.mkdir()
        self.log = self.root / "calls.log"
        self.log.touch()
        self.write_tool("jadx", JADX)
        self.write_tool("java", JAVA)
        self.write_tool("timeout", TIMEOUT)
        (self.root / "fernflower.jar").touch()
        self.jar = self.root / "input.jar"
        self.jar.write_bytes(archive_bytes({"a.class": "x"}))

    def write_tool(self, name, content):
        path = self.tools / name
        path.write_text(content, encoding="utf-8", newline="\n")
        path.chmod(0o755)

    def invoke(self, *args, env=None, path=None):
        full_env = {k: v for k, v in os.environ.items()
                    if k not in ("JADX_OPTS", "JAVA_OPTS", "JAVA_TOOL_OPTIONS",
                                 "JDK_JAVA_OPTIONS", "FERNFLOWER_TIMEOUT_SECONDS")}
        full_env.update({
            "PATH": path or f"{self.tools}{os.pathsep}{os.environ['PATH']}",
            "HOME": str(self.root),
            "CALL_LOG": str(self.log),
            "FERNFLOWER_JAR_PATH": str(self.root / "fernflower.jar"),
        })
        full_env.update(env or {})
        return subprocess.run(
            ["bash", str(SCRIPT), "-o", str(self.root / "out"), *args],
            env=full_env, capture_output=True, text=True, timeout=120)

    def calls(self, prefix):
        return [line[len(prefix) + 2:] for line in self.log.read_text().splitlines()
                if line.startswith(prefix + ": ")]

    # --- timeout ---

    def test_jadx_has_no_timeout_by_default(self):
        result = self.invoke(str(self.jar))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), [])
        self.assertEqual(len(self.calls("jadx-args")), 1)

    def test_timeout_option_limits_jadx(self):
        result = self.invoke("--timeout", "42", str(self.jar))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), ["42s jadx"])

    def test_fernflower_default_timeout_is_900(self):
        result = self.invoke("--engine", "fernflower", str(self.jar))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), ["900s java"])

    def test_fernflower_timeout_env_is_honoured(self):
        result = self.invoke("--engine", "fernflower", str(self.jar),
                             env={"FERNFLOWER_TIMEOUT_SECONDS": "77"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), ["77s java"])

    def test_fernflower_timeout_env_zero_disables(self):
        result = self.invoke("--engine", "fernflower", str(self.jar),
                             env={"FERNFLOWER_TIMEOUT_SECONDS": "0"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), [])

    def test_timeout_option_overrides_env(self):
        result = self.invoke("--engine", "both", "--timeout", "5", str(self.jar),
                             env={"FERNFLOWER_TIMEOUT_SECONDS": "77"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), ["5s jadx", "5s java"])

    def test_timeout_zero_disables_both(self):
        result = self.invoke("--engine", "both", "--timeout", "0", str(self.jar))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), [])

    def test_gtimeout_is_used_when_timeout_is_missing(self):
        (self.tools / "timeout").rename(self.tools / "gtimeout")
        result = self.invoke("--timeout", "9", str(self.jar), path=self.path_without_timeout())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("timeout-args"), ["9s jadx"])

    def path_without_timeout(self):
        """A PATH with the fakes and every system tool except timeout / gtimeout."""
        system = self.root / "sysbin"
        system.mkdir()
        for directory in os.environ["PATH"].split(os.pathsep):
            if not os.path.isdir(directory):
                continue
            for entry in os.listdir(directory):
                target = system / entry
                if entry in ("timeout", "gtimeout", "jadx", "java") or target.is_symlink() or target.exists():
                    continue
                try:
                    target.symlink_to(Path(directory) / entry)
                except OSError:
                    pass
        return f"{self.tools}{os.pathsep}{system}"

    def test_works_without_timeout_command(self):
        # Stock macOS has no `timeout`: the default run must not depend on it.
        (self.tools / "timeout").unlink()
        path = self.path_without_timeout()
        for engine in ("jadx", "fernflower"):
            with self.subTest(engine=engine):
                shutil.rmtree(self.root / "out", ignore_errors=True)
                result = self.invoke("--engine", engine, str(self.jar), path=path)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertNotIn("command not found", result.stderr)

    def test_explicit_timeout_without_command_warns_and_runs(self):
        (self.tools / "timeout").unlink()
        result = self.invoke("--timeout", "9", str(self.jar), path=self.path_without_timeout())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("--timeout ignored", result.stderr)

    def test_invalid_values_are_rejected(self):
        for args in (("--timeout", "abc"), ("--threads", "0"), ("--heap", "lots")):
            with self.subTest(args=args):
                result = self.invoke(*args, str(self.jar))
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertEqual(self.calls("jadx-args"), [])

    # --- threads / heap ---

    def test_threads_are_passed_to_jadx(self):
        result = self.invoke("--threads", "3", str(self.jar))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(" -j 3 ", self.calls("jadx-args")[0])

    def test_small_input_keeps_tool_default_heap(self):
        result = self.invoke("--engine", "both", str(self.jar))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("jadx-JADX_OPTS"), [""])
        self.assertEqual(self.calls("jadx-JAVA_OPTS"), ["<unset>"])
        self.assertNotIn("-Xmx", self.calls("java-args")[0])

    def test_user_jvm_options_are_preserved(self):
        result = self.invoke(str(self.jar), env={"JAVA_OPTS": "-Dfoo=1", "JADX_OPTS": "-Dbar=2"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("jadx-JAVA_OPTS"), ["-Dfoo=1"])
        self.assertEqual(self.calls("jadx-JADX_OPTS"), ["-Dbar=2"])

    def test_heap_option_is_appended(self):
        result = self.invoke("--engine", "both", "--heap", "3g", str(self.jar),
                             env={"JADX_OPTS": "-Dbar=2"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("jadx-JADX_OPTS"), ["-Dbar=2 -Xmx3g"])
        self.assertTrue(self.calls("java-args")[0].startswith("-Xmx3g -jar "))

    def large_input(self):
        big = self.root / "big.jar"
        with open(big, "wb") as handle:
            handle.write(archive_bytes({"a.class": "x"}))
            handle.truncate(31 * 1024 * 1024)
        return big

    def test_large_input_is_auto_sized(self):
        result = self.invoke("--engine", "both", str(self.large_input()))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("jadx-JADX_OPTS"), ["-Xmx4g"])
        self.assertTrue(self.calls("java-args")[0].startswith("-Xmx4g -jar "))

    def test_auto_size_yields_to_user_heap(self):
        result = self.invoke(str(self.large_input()), env={"JAVA_OPTS": "-Xmx12g"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("jadx-JADX_OPTS"), [""])
        self.assertEqual(self.calls("jadx-JAVA_OPTS"), ["-Xmx12g"])

    def test_auto_size_yields_to_ram_sized_jadx(self):
        self.write_tool("jadx", JADX_RAM_SIZED)
        result = self.invoke(str(self.large_input()))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("jadx-JADX_OPTS"), [""])
        shutil.rmtree(self.root / "out")
        result = self.invoke("--heap", "5g", str(self.large_input()))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.calls("jadx-JADX_OPTS")[-1], "-Xmx5g")

    # --- bundles ---

    def bundle(self, entries):
        path = self.root / "app.xapk"
        path.write_bytes(archive_bytes(entries))
        return path

    def test_bundle_with_a_failing_apk_continues_and_fails(self):
        good = archive_bytes({"classes.dex": "dex"})
        bad = archive_bytes({"classes.dex": "dex", "fail.marker": ""})
        result = self.invoke(str(self.bundle({"a_bad.apk": bad, "b_good.apk": good})))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(len(self.calls("jadx-args")), 2)
        self.assertTrue((self.root / "out/b_good/sources/smoke/Mock.java").is_file())
        self.assertIn("a_bad.apk", result.stderr)
        self.assertIn("finished with errors", result.stdout)
        self.assertNotIn("decompilation complete", result.stdout)

    def test_bundle_without_failures_succeeds(self):
        good = archive_bytes({"classes.dex": "dex"})
        result = self.invoke(str(self.bundle({"a.apk": good, "b.apk": good})))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("decompilation complete", result.stdout)


if __name__ == "__main__":
    unittest.main()
