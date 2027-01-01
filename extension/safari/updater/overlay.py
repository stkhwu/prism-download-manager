#!/usr/bin/env python3
"""Bundle the Safari changes once, then merge them into verified Prism release trees."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

BASE = "d23c564209e005a86e151b515910142e4c62a25a"
FEATURE = "d760d0b6ce1610327da39ed531f5c2e86b8d71d9"
RESOURCE = "SafariOverlay.json"
SCRIPTS = {"extension/safari/build.sh", "extension/safari/test.sh"}
PATHS = [
    "app/src-tauri", "app/src/lib/api.ts", "app/src/views", "app/src/locales",
    *sorted(SCRIPTS), "extension/safari/native", "extension/safari/tests", "extension/safari/web",
]


def git(root, *args):
    p = subprocess.run(["/usr/bin/git", "--no-replace-objects", *args], cwd=root,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding="utf-8")
    if p.returncode:
        raise ValueError(p.stderr.strip() or "Could not read the pinned Safari source.")
    return p.stdout


def prepare(root: Path, resources: Path):
    """Store base blobs too, so even a shallow release checkout can merge offline."""
    files, locales = {}, {}
    changes = git(root, "diff", "--name-status", "--no-renames", BASE, FEATURE, "--", *PATHS)
    for line in changes.splitlines():
        kind, name = line.split("\t")
        if kind not in ("A", "M"):
            raise ValueError("Unexpected Safari change in " + name)
        old = git(root, "show", BASE + ":" + name) if kind == "M" else None
        new = git(root, "show", FEATURE + ":" + name)
        if name.startswith("app/src/locales/"):
            before, after = json.loads(old), json.loads(new)
            if any(after.get(k) != v for k, v in before.items()):
                raise ValueError("Expected only new translations in " + name)
            locales[name] = {k: v for k, v in after.items() if k not in before}
        else:
            files[name] = [old, new]
    overlay = {"base": BASE, "feature": FEATURE, "files": files, "locales": locales}
    resources.mkdir(parents=True, exist_ok=True)
    (resources / RESOURCE).write_text(json.dumps(overlay, ensure_ascii=False), encoding="utf-8")


def merge_code(name, current, base, feature):
    if current == base or current == feature:
        return feature
    if current is None or base is None:
        raise ValueError("Safari source conflict in " + name)
    with tempfile.TemporaryDirectory() as temp:
        for label, value in (("release", current), ("base", base), ("feature", feature)):
            (Path(temp) / label).write_text(value, encoding="utf-8")
        try:
            return git(temp, "merge-file", "-p", "release", "base", "feature")
        except ValueError as error:
            raise ValueError("Safari source conflict in " + name) from error


def merge_locale(name, current, additions):
    catalog = json.loads(current)
    if not isinstance(catalog, dict):
        raise ValueError("Invalid catalog " + name)
    if any(k in catalog and catalog[k] != v for k, v in additions.items()):
        raise ValueError("Safari translation conflict in " + name)
    extra = {k: v for k, v in additions.items() if k not in catalog}
    if not extra:
        return current
    # Append only our keys. The last upstream key and its order change frequently.
    head, _, tail = current.rpartition("}")
    return head.rstrip() + ("," if catalog else "") + json.dumps(extra, ensure_ascii=False, indent=2)[1:] + tail


def merge_lock(current):
    """Add the existing cc crate to prism-app without replacing the release lockfile."""
    packages = current.split("[[package]]")
    apps = [i for i, text in enumerate(packages) if text.startswith('\nname = "prism-app"\n')]
    if len(apps) != 1 or sum(text.startswith('\nname = "cc"\nversion = "1.') for text in packages) != 1:
        raise ValueError("Unexpected prism-app or cc entry in Cargo.lock")
    index = apps[0]
    section = packages[index]
    match = re.search(r'(?m)^dependencies = \[\n((?: "[^"\n]+",\n)+)\]', section)
    if not match:
        raise ValueError("Unexpected prism-app dependency list in Cargo.lock")
    lines = match.group(1).splitlines(keepends=True)
    if ' "cc",\n' not in lines:
        if any(line.startswith(' "cc ') for line in lines):
            raise ValueError("Ambiguous cc dependency in Cargo.lock")
        pos = next((i for i, line in enumerate(lines) if line > ' "cc"'), len(lines))
        lines.insert(pos, ' "cc",\n')
        packages[index] = section[:match.start(1)] + "".join(lines) + section[match.end(1):]
    return "[[package]]".join(packages)


def apply(source: Path, resources: Path):
    """Resolve all conflicts in memory before changing the disposable checkout."""
    source = source.resolve()
    data = json.loads((resources / RESOURCE).read_text(encoding="utf-8"))
    if data["base"] != BASE or data["feature"] != FEATURE or not SCRIPTS.issubset(data["files"]):
        raise ValueError("Unexpected Safari overlay revision")
    if Path(git(source, "rev-parse", "--show-toplevel").strip()).resolve() != source or git(source, "status", "--porcelain"):
        raise ValueError("Expected a clean Prism release checkout")
    changes = {}
    for name in [*data["files"], *data["locales"], "Cargo.lock"]:
        path = source / name
        if path.resolve() != path or not path.is_relative_to(source) or (path.exists() and not path.is_file()):
            raise ValueError("Unexpected source path " + name)
        if name == "Cargo.lock":
            updated = merge_lock(path.read_text(encoding="utf-8"))
        elif name in data["locales"]:
            updated = merge_locale(name, path.read_text(encoding="utf-8"), data["locales"][name])
        else:
            current = path.read_text(encoding="utf-8") if path.exists() else None
            updated = merge_code(name, current, *data["files"][name])
        changes[name] = updated
    for name, updated in changes.items():
        path = source / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(updated, encoding="utf-8")
        if name in SCRIPTS:
            path.chmod(0o755)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("prepare", "apply"))
    parser.add_argument("source", type=Path)
    parser.add_argument("resources", type=Path)
    args = parser.parse_args()
    try:
        (prepare if args.action == "prepare" else apply)(args.source, args.resources)
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit("Safari overlay failed: " + str(error))
