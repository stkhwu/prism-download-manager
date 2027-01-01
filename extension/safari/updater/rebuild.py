"""Build in an empty directory. Only the Swift installer can replace Prism."""
import os
from pathlib import Path
import platform
import shutil
import signal
import subprocess
import sys

RES = Path(__file__).resolve().parent
sys.path.insert(0, str(RES))
import toolchain


def step(percent, message):
    print(f"{percent} {message}", flush=True)
    print(f"\n--- {message}", file=sys.stderr, flush=True)


def run(*args, cwd, timeout=600, **extra):
    # Only this script sends progress to stdout. Keep compiler output in the local log.
    process = subprocess.Popen(args, cwd=cwd, stdout=sys.stderr, start_new_session=True,
                               env={**os.environ, **extra})
    try:
        status = process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
        raise
    if status:
        raise RuntimeError(f"{args[0]} exited with status {status}")


def check_ui(source, app):
    # Tauri embeds the compressed JS and the Vite asset names in the executable.
    # Match the compiled chunks containing both the command and the actual row.
    assets = list((source / "app/dist/assets").glob("*.js"))
    binary = (app / "Contents/MacOS/prism").read_bytes()
    for marker in (b"open_safari_settings", b"Prism for Safari is enabled", b"Safari Settings"):
        if not any(marker in file.read_bytes() and f"assets/{file.name}".encode() in binary
                   for file in assets):
            raise ValueError(f"Safari settings asset missing for {marker!r}")


def build(scratch, version, identity, cache):
    source = scratch / "source"
    if shutil.disk_usage(scratch).free < 8 * 1024**3:
        raise ValueError("Free at least 8 GB for the temporary build.")
    step(5, f"Verifying Prism v{version} against its GitHub release…")
    run("/usr/bin/python3", "-I", "-S", RES / "verify_source.py", scratch, version,
        scratch / "latest.json", cwd=scratch)
    step(12, "Applying the Safari extension and settings changes…")
    run("/usr/bin/python3", "-I", "-S", RES / "overlay.py", "apply", source, RES, cwd=scratch)
    step(17, "Preparing the local Node and Rust tools…")
    tools = toolchain.ensure(cache)
    os.environ.update(
        PATH=str(tools) + ":/usr/bin:/bin:/usr/sbin:/sbin",
        CARGO_HOME=str(cache / "cargo"), CARGO_NET_RETRY="4", CARGO_BUILD_JOBS="8",
        CARGO_PROFILE_RELEASE_LTO="off", CARGO_PROFILE_RELEASE_CODEGEN_UNITS="16",
        CARGO_PROFILE_RELEASE_OPT_LEVEL="2", MACOSX_DEPLOYMENT_TARGET="11.0",
        npm_config_userconfig="/dev/null", npm_config_cache=str(cache / "npm"),
        npm_config_update_notifier="false", CI="true",
    )
    step(22, "Installing locked dependencies…")
    for folder in ("app", "extension"):
        run("npm", "ci", "--no-audit", "--no-fund", "--ignore-scripts", cwd=source / folder)
    run("cargo", "fetch", "--locked", "--target", toolchain.HOST, cwd=source, timeout=1200)
    step(31, "Testing the Safari settings panel…")
    run("npm", "test", "--", "src/views/SafariIntegration.test.tsx", cwd=source / "app")
    run("npm", "run", "build", cwd=source / "extension")
    step(37, "Building Prism’s native browser helper…")
    lock = (source / "Cargo.lock").read_bytes()
    run("node", "scripts/build-sidecar.mjs", "--target", toolchain.HOST, cwd=source, timeout=1200)
    step(48, "Compiling Prism and its settings panel. This can take several minutes…")
    run("npm", "run", "tauri", "--", "build", "--target", toolchain.HOST, "--bundles", "app",
        cwd=source / "app", timeout=3600)
    if (source / "Cargo.lock").read_bytes() != lock:
        raise ValueError("The build changed the release's dependency lock.")
    app = source / "target" / toolchain.HOST / "release/bundle/macos/Prism.app"
    check_ui(source, app)
    step(78, "Building and signing Prism for Safari…")
    safari = source / "extension/safari"
    result = scratch / "signed"
    run("/bin/bash", safari / "build.sh", app, result, cwd=source, APPLE_SIGNING_IDENTITY=identity)
    step(83, "Testing Safari link capture and the browser extension…")
    # The optional WKWebExtension loader first shipped in macOS 15.4.
    macos = tuple(int(v) for v in platform.mac_ver()[0].split(".")[:2])
    webkit = [result / "Prism.app"] if macos >= (15, 4) else []
    run("/bin/bash", safari / "test.sh", *webkit, cwd=source)
    check_ui(source, result / "Prism.app")


if __name__ == "__main__":
    build(Path.cwd(), sys.argv[1], sys.argv[2], Path(sys.argv[3]))
