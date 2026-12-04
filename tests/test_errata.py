import importlib.util
import io
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("update_errata", Path(__file__).resolve().parents[1]
                                             / "tools/errata/update.py")
errata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(errata)


class SelectionTests(unittest.TestCase):
    def test_default_updates_each_release(self):
        releases = sorted(json.loads((errata.OPENBSD / "releases.json").read_text())["releases"])
        for args in ([], ["--all"]):
            pairs = list(errata.selections(args))
            self.assertEqual([src.stem for src, _ in pairs], releases)
            for source, output in pairs:
                self.assertEqual(output, Path("pkgs/openbsd/errata") / source.name)

    def test_local_registry_selects_its_own_release(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "my-errata.json"
            def selected(*args):
                return list(errata.selections([*args, str(output)]))[0][0].stem

            pins = json.loads((errata.OPENBSD / "releases.json").read_text())
            other = next(version for version in pins["releases"] if version != pins["default"])
            self.assertEqual(selected(), pins["default"])
            self.assertEqual(selected("--release", other), other)
            output.write_text(json.dumps({"release": other}))
            self.assertEqual(selected(), other)
            with self.assertRaises(SystemExit):
                selected("--release", pins["default"])


class AssignmentTests(unittest.TestCase):
    def match(self, directories, paths, targets):
        message = "(cd /usr/src && patch -p0)\n"
        message += "".join(f"    cd {directory}\n" for directory in directories)
        message += "".join(f"Index: {path}\n" for path in paths)
        return errata.assignments(message, targets)

    def test_separate_and_shared_sources(self):
        directories = ["/usr/src/lib/example", "/usr/src/bin/tool"]
        paths = ["lib/example/shared.c", "bin/tool/main.c"]
        targets = {"lib/example": ["library", "combined"], "bin/tool": "combined"}
        self.assertEqual(self.match(directories, paths, targets),
                         {"library": ["lib/example/shared.c"], "combined": []})

    def test_unmapped_builds_stay_pending(self):
        targets = {"lib/example": "library", "bin/tool": "tool"}
        for directory in ("/usr/src/bin/tool", "/usr/src/unknown", "/usr/xenocara/tool"):
            with self.subTest(directory=directory):
                self.assertEqual(self.match(["/usr/src/lib/example", directory],
                                            ["lib/example/shared.c"], targets), {})

    def test_unknown_rebuild_step_stays_pending(self):
        message = ("(cd /usr/src && patch -p0)\n    cd /usr/src/lib/example\n"
                   "    make -C /usr/src/bin/tool install\nIndex: lib/example/shared.c\n")
        self.assertEqual(errata.assignments(message, {"lib/example": "library"}), {})


@unittest.skipUnless(shutil.which("signify"), "requires OpenBSD signify")
class ErrataTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.key = self.work / "test.pub"
        self.secret = self.work / "test.sec"
        subprocess.run(["signify", "-G", "-n", "-p", self.key, "-s", self.secret], check=True)
        self.baseline = {"release": "8.0", "packages": {}, "unassigned": {},
                         "targets": {"sbin/isakmpd": "isakmpd"}}
        self.output = self.work / "local.json"
        self.archive = self.work / "patches.tar.gz"

    def sign(self, name, paths):
        file = self.work / (name + ".patch.sig")
        message = self.work / "message"
        message.write_text(f"OpenBSD 8.0 errata {name[:3]}, test\n"
                           f"signify -Vep key -x {file.name} -m - | (cd /usr/src && patch -p0)\n"
                           "    cd /usr/src/sbin/isakmpd\n"
                           + "".join(f"Index: {path}\n" for path in paths))
        subprocess.run(["signify", "-Se", "-s", self.secret, "-m", message, "-x", file], check=True)
        return file.read_bytes()

    def refresh(self, entries):
        with tarfile.open(self.archive, "w:gz") as tar:
            for name, contents in entries.items():
                path = name if "/" in name else f"common/{name}"
                entry = tarfile.TarInfo(f"8.0/{path}.patch.sig")
                entry.size = len(contents)
                tar.addfile(entry, io.BytesIO(contents))
        return errata.update(self.archive, self.work, self.output, self.baseline, self.key)

    def test_architecture_directories(self):
        amd64 = self.sign("001_amd", ["sbin/isakmpd/amd.c"])
        sparc64 = self.sign("001_sparc", ["sbin/isakmpd/sparc.c"])
        result = self.refresh({"amd64/001_amd": amd64, "sparc64/001_sparc": sparc64})
        self.assertEqual(set(result["packages"]["isakmpd"]), {"amd64/001_amd", "sparc64/001_sparc"})
        with self.assertRaises(ValueError):
            self.refresh({"amd64/001_amd": amd64, "amd64/001_sparc": sparc64})

    def test_comment_survives_until_assignment(self):
        entries = {"001_library": self.sign("001_library", ["lib/example/a.c"])}
        key = "common/001_library"
        previous = self.refresh(entries)
        digest = previous["unassigned"][key]
        previous["unassigned"][key] = {"hash": digest, "comment": "Provided by another package."}
        self.output.write_text(json.dumps(previous))
        self.assertEqual(self.refresh(entries), previous)
        previous["unassigned"].clear()
        previous["packages"]["library"] = {key: digest}
        self.baseline = previous
        self.assertEqual(self.refresh(entries), previous)

    def test_wrong_release_is_rejected(self):
        first = self.sign("001_first", ["sbin/isakmpd/a.c"])
        self.baseline["release"] = "7.9"
        with self.assertRaises(ValueError):
            self.refresh({"001_first": first})
        self.assertFalse(self.output.exists())

    def test_refresh_preserves_reviewed_owners(self):
        paths = ["lib/example/a.c", "lib/other/b.c"]
        entries = {name: self.sign(name, paths) for name in ("001_reviewed", "002_pending")}
        first = self.refresh(entries)
        key = "common/001_reviewed"
        digest = first["unassigned"].pop(key)
        first["packages"] = {name: {key: {"hash": digest, "files": [path]}}
                             for name, path in zip(("example", "other"), paths)}
        self.baseline = first
        self.assertEqual(self.refresh(entries), first)
        stale = json.loads(self.output.read_bytes())
        del stale["packages"]["other"]
        self.output.write_text(json.dumps(stale))
        self.assertEqual(self.refresh(entries), first)

    def test_refresh_and_incomplete_updates(self):
        first = self.sign("001_first", ["sbin/isakmpd/a.c"])
        second = self.sign("002_second", ["sbin/isakmpd/a.c", "lib/libc/b.c"])
        entries = {"001_first": first, "002_second": second}
        result = self.refresh(entries)
        self.assertIn("common/001_first", result["packages"]["isakmpd"])
        self.assertIn("common/002_second", result["unassigned"])
        before = self.output.read_bytes()
        inode = self.output.stat().st_ino
        self.refresh(entries)
        self.assertEqual(self.output.stat().st_ino, inode)
        changed = self.sign("001_first", ["sbin/isakmpd/other.c"])
        for invalid in ({"001_first": first}, {"001_first": second}, {**entries, "001_first": changed},
                        {**entries, "002_second": second + b"changed"}):
            with self.subTest(entries=invalid.keys()):
                with self.assertRaises((ValueError, subprocess.CalledProcessError)):
                    self.refresh(invalid)
                self.assertEqual(self.output.read_bytes(), before)
