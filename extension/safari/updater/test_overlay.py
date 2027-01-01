"""Offline integration checks. Run with python3 -I -S test_overlay.py in a full fork checkout."""
import json
from pathlib import Path
import runpy
import tempfile
import unittest

overlay = runpy.run_path(str(Path(__file__).with_name("overlay.py")))
git, prepare, apply = (overlay[key] for key in ("git", "prepare", "apply"))
root = Path(__file__).resolve().parents[3]


class OverlayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.resources = Path(temp.name)
        prepare(root, cls.resources)
        cls.bundle = json.loads((cls.resources / overlay["RESOURCE"]).read_bytes())
        cls.paths = [*cls.bundle["files"], *cls.bundle["locales"], "Cargo.lock"]

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tree = Path(temp.name)
        git(self.tree, "init", "--quiet", "--template=")
        for name in self.paths:
            if self.bundle["files"].get(name, [True])[0] is None:
                continue
            file = self.tree / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(git(root, "show", overlay["BASE"] + ":" + name), encoding="utf-8")

    def snapshot(self):
        git(self.tree, "add", ".")
        git(self.tree, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "-c", "core.hooksPath=/dev/null", "commit", "--no-gpg-sign", "-qm", "Release fixture")

    def test_original_release(self):
        self.snapshot()
        apply(self.tree, self.resources)
        for name in self.paths:
            file = self.tree / name
            self.assertEqual(file.read_text(encoding="utf-8"), git(root, "show", overlay["FEATURE"] + ":" + name), name)
            if name in overlay["SCRIPTS"]:
                self.assertTrue(file.stat().st_mode & 0o111)

    def test_newer_release(self):
        lock = self.tree / "Cargo.lock"
        newer = lock.read_bytes().replace(b'1.4.6"', b'1.4.7"').replace(b' "arboard",', b' "arboard",\n "bonus",')
        lock.write_bytes(newer)
        locale = self.tree / "app/src/locales/de.json"
        locale.write_bytes(json.dumps({**json.loads(locale.read_bytes()), "Extra": "Zusatz"}).encode())
        api = self.tree / "app/src/lib/api.ts"
        api.write_bytes(b"// Newer Prism\n" + api.read_bytes())
        self.snapshot()
        apply(self.tree, self.resources)
        self.assertEqual(lock.read_bytes(), newer.replace(b' "bonus",\n "drag",', b' "bonus",\n "cc",\n "drag",'))
        self.assertEqual(json.loads(locale.read_bytes())["Extra"], "Zusatz")
        self.assertTrue(api.read_bytes().startswith(b"// Newer Prism\n"))
        self.assertIn(b"open_safari_settings", api.read_bytes())

    def test_overlapping_code_and_locale_conflicts_preserve_clean_tree(self):
        for name, old, new in (
            ("app/src/views/BrowserConnect.tsx", b"function pickDefault(", b"function newDefault("),
            ("app/src/locales/de.json", b"{", b'{"Safari Settings": "other",'),
        ):
            with self.subTest(name=name):
                file = self.tree / name
                original = file.read_bytes()
                file.write_bytes(original.replace(old, new, 1))
                self.snapshot()
                with self.assertRaisesRegex(ValueError, "conflict"):
                    apply(self.tree, self.resources)
                self.assertEqual(git(self.tree, "status", "--porcelain"), "")
                file.write_bytes(original)


if __name__ == "__main__":
    unittest.main()
