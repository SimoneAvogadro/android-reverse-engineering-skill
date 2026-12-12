"""Bundle splits without DEX code are skipped; hostile bundles stay contained.

Covers the behaviour added by PR #31 on top of the bundle formats of PR #40.
Offline: the only decompiler is a fake `jadx` that fails on an APK without
classes*.dex, like the real one ("No classes for decompile!").

Run: python3 -m unittest discover -s tests -p test_decompile_dexless_splits.py -v
Requires Bash and unzip.
"""

import io
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest
import zipfile


SCRIPT = (Path(__file__).resolve().parents[1]
          / "plugins/android-reverse-engineering/skills/android-reverse-engineering/scripts/decompile.sh")

JADX = r'''#!/usr/bin/env bash
set -eu
out=""
while [[ $# -gt 1 ]]; do
  case "$1" in
    -d) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
input="$1"
if ! unzip -Z1 "$input" | grep -qE '^classes[0-9]*\.dex$'; then
  echo "ERROR - No classes for decompile!" >&2
  exit 1
fi
basename "$input" >> "$JADX_LOG"
mkdir -p "$out/sources/smoke"
echo "class Mock {}" > "$out/sources/smoke/Mock.java"
'''


def archive_bytes(entries):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as archive:
        for name, content in entries.items():
            archive.writestr(name, content)
    return buf.getvalue()


@unittest.skipUnless(shutil.which("bash") and shutil.which("unzip"), "Bash and unzip are required")
class DexlessSplitTests(unittest.TestCase):
    def invoke(self, ext, entries):
        tmp = tempfile.TemporaryDirectory(prefix="dexless split ")
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        tools = root / "bin"
        tools.mkdir()
        jadx = tools / "jadx"
        jadx.write_text(JADX, encoding="utf-8", newline="\n")
        jadx.chmod(0o755)
        (root / "tmp").mkdir()
        (root / "home").mkdir()
        bundle = root / ("app bundle." + ext)
        bundle.write_bytes(archive_bytes(entries))
        env = os.environ.copy()
        env.update({
            "PATH": str(tools) + os.pathsep + env["PATH"],
            "TMPDIR": str(root / "tmp"), "HOME": str(root / "home"),
            "JADX_LOG": str(root / "jadx.log"),
        })
        result = subprocess.run(
            ["bash", str(SCRIPT), "-o", str(root / "out"), str(bundle)],
            cwd=root, env=env, capture_output=True, text=True, timeout=30,
        )
        return result, root

    def test_config_splits_are_skipped_and_listed(self):
        code = archive_bytes({"classes.dex": b"fixture", "classes2.dex": b"fixture"})
        native = archive_bytes({"lib/arm64-v8a/libgame.so": b"fixture"})
        # A file merely named like a DEX in a subfolder must not count as code.
        decoy = archive_bytes({"assets/classes.dex": b"fixture"})
        for ext in ("xapk", "apks", "apkm"):
            with self.subTest(ext=ext):
                result, root = self.invoke(ext, {
                    "base.apk": code,
                    "config.arm64_v8a.apk": native,
                    "config.decoy.apk": decoy,
                })
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual((root / "jadx.log").read_text().split(), ["base.apk"])
                self.assertTrue((root / "out/base/sources/smoke/Mock.java").is_file())
                self.assertFalse((root / "out/config.arm64_v8a").exists())
                self.assertIn("Skipped split APKs without DEX code", result.stdout)
                self.assertIn("  - config.arm64_v8a.apk", result.stdout)
                self.assertIn("  - config.decoy.apk", result.stdout)
                self.assertIn(f"=== {ext.upper()} decompilation complete ===", result.stdout)
                self.assertEqual(list((root / "tmp").iterdir()), [])

    def test_bundle_with_only_code_apks_reports_no_skips(self):
        code = archive_bytes({"classes.dex": b"fixture"})
        result, root = self.invoke("apks", {"base.apk": code, "feature.apk": code})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((root / "jadx.log").read_text().split(), ["base.apk", "feature.apk"])
        self.assertNotIn("Skipped split APKs", result.stdout)


def hostile_bundle(secret):
    """A bundle whose manifest.json, extra APK and OBB are symlinks to `secret`."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as archive:
        archive.writestr("base.apk", archive_bytes({"classes.dex": b"fixture"}))
        for name in ("manifest.json", "leak.apk", "data.obb"):
            info = zipfile.ZipInfo(name)
            info.create_system = 3  # Unix: honour the mode bits below
            info.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(info, str(secret))
    return buf.getvalue()


@unittest.skipUnless(shutil.which("bash") and shutil.which("unzip"), "Bash and unzip are required")
class UntrustedBundleTests(unittest.TestCase):
    def run_raw(self, ext, raw):
        tmp = tempfile.TemporaryDirectory(prefix="hostile bundle ")
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        tools = root / "bin"
        tools.mkdir()
        jadx = tools / "jadx"
        jadx.write_text(JADX, encoding="utf-8", newline="\n")
        jadx.chmod(0o755)
        (root / "tmp").mkdir()
        (root / "home").mkdir()
        secret = root / "secret.txt"
        secret.write_text("TOP-SECRET-CONTENT")
        bundle = root / ("hostile." + ext)
        bundle.write_bytes(raw(secret) if callable(raw) else raw)
        env = os.environ.copy()
        env.update({
            "PATH": str(tools) + os.pathsep + env["PATH"],
            "TMPDIR": str(root / "tmp"), "HOME": str(root / "home"),
            "JADX_LOG": str(root / "jadx.log"),
        })
        result = subprocess.run(
            ["bash", str(SCRIPT), "-o", str(root / "out"), str(bundle)],
            cwd=root, env=env, capture_output=True, text=True, timeout=30,
        )
        return result, root

    def test_symlinks_inside_a_bundle_never_expose_local_files(self):
        for ext in ("xapk", "apks", "apkm"):
            with self.subTest(ext=ext):
                result, root = self.run_raw(ext, hostile_bundle)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertNotIn("TOP-SECRET-CONTENT", result.stdout + result.stderr)
                self.assertNotIn("manifest found", result.stdout)
                self.assertNotIn("leak.apk", result.stdout)
                self.assertNotIn("data.obb", result.stdout)
                self.assertEqual((root / "jadx.log").read_text().split(), ["base.apk"])
                leaked = [p for p in (root / "out").rglob("*")
                          if p.is_file() and "TOP-SECRET" in p.read_text(errors="replace")]
                self.assertEqual(leaked, [])
                self.assertFalse((root / "out/xapk-manifest.json").exists())
                self.assertEqual(list((root / "tmp").iterdir()), [])

    def test_manifest_control_characters_are_not_echoed(self):
        raw = archive_bytes({
            "base.apk": archive_bytes({"classes.dex": b"fixture"}),
            "manifest.json": '{"name":"a\x1b[2Jb\x07"}',
        })
        result, root = self.run_raw("xapk", raw)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('{"name":"a[2Jb"}', result.stdout)
        self.assertNotIn("\x1b", result.stdout)
        # The preserved copy stays byte-identical to the original.
        self.assertIn("\x1b", (root / "out/xapk-manifest.json").read_text())

    def test_failed_extraction_leaves_no_temporary_directory(self):
        result, root = self.run_raw("apks", b"PK\x03\x04 truncated, not a real archive")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((root / "jadx.log").exists())
        self.assertEqual(list((root / "tmp").iterdir()), [])


if __name__ == "__main__":
    unittest.main()
