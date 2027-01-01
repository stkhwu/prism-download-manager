"""Private, checksum-pinned Apple silicon build tools. No system installs or shell edits."""
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile

RUST = "1.101.0"
NODE = "24.24.0"
HOST = "aarch64-apple-darwin"
DIST = "https://static.rust-lang.org/dist/2026-12-24"
# SHA-256 values from the official Rust channel manifest and Node SHASUMS256.txt.
RUST_PACKAGES = {
    "rustc": "363255fc6383e76914f449499d3262fffa7cedbd1f3141f43a042656372ed1f4",
    "cargo": "b0605e3bfa84d23e6566f91c8b7451b75f45ea20bb43ebb86c646c48ddfc6d37",
    "rust-std": "7122678529507c84881fe191fa2be6d28014b9cbf73723853d161680bffe2b0d",
}
NODE_HASH = "a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14"


def unpack(url, expected, dest, component=None):
    print("Preparing", url.rsplit("/", 1)[1], file=sys.stderr, flush=True)
    archive = dest.parent / "download"
    subprocess.run(["/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir",
                    "=https", "--max-redirs", "5", "--retry", "3", "--connect-timeout", "15",
                    "--max-time", "300", "--max-filesize", "300000000", "-o", archive, url],
                   check=True, timeout=950)
    digest = sha256()
    with archive.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError("Build tool checksum mismatch")
    args = ["--strip-components", "1"]
    if component:
        args = ["--strip-components", "2", component]
    subprocess.run(["/usr/bin/tar", "-xf", archive, "-C", dest, "--no-same-owner", *args],
                   check=True, timeout=120)
    archive.unlink()


def ensure(cache: Path):
    cache.mkdir(parents=True, exist_ok=True, mode=0o700)
    final = cache / f"node-{NODE}-rust-{RUST}"
    if final.is_dir():
        return final / "bin"
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        tools = Path(tmp) / "tools"
        tools.mkdir()
        unpack(f"https://nodejs.org/dist/v{NODE}/node-v{NODE}-darwin-arm64.tar.gz",
               NODE_HASH, tools)
        for name, digest in RUST_PACKAGES.items():
            folder = f"{name}-{RUST}-{HOST}"
            component = f"rust-std-{HOST}" if name == "rust-std" else name
            unpack(f"{DIST}/{folder}.tar.xz", digest, tools, f"{folder}/{component}")
        for binary in ("node", "rustc", "cargo"):
            subprocess.run([tools / "bin" / binary, "--version"], stdout=sys.stderr, check=True, timeout=30)
        tools.rename(final)
    return final / "bin"
