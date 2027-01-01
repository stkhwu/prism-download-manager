"""Check out only the Prism source that produced the signed release manifest."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

REPO = "FortoGraphy/prism-download-manager"
REPO_ID = "1420521458"
WORKFLOW = REPO + "/.github/workflows/release.yml"


def verify(scratch, version, manifest):
    gh = next((path for path in ("/opt/homebrew/bin/gh", "/usr/local/bin/gh")
               if os.access(path, os.X_OK)), None)
    if not gh:
        sys.exit("Install GitHub CLI (gh) with Homebrew to verify Prism releases. No login is needed.")
    if not re.fullmatch(r"[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}", version):
        sys.exit("Expected a stable Prism version.")
    dest = scratch / "source"
    if os.path.lexists(dest):
        sys.exit("A source folder already exists. Use a fresh workspace.")
    data = manifest.read_bytes()
    if json.loads(data).get("version") != version:
        sys.exit("The update manifest does not match the requested version.")
    ref = "refs/tags/v" + version
    digest = hashlib.sha256(data).hexdigest()

    with tempfile.TemporaryDirectory(dir=scratch) as temp:
        root = Path(temp)
        # No local Git settings, credential helpers, hooks or GitHub login needed.
        env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=temp, TMPDIR=temp,
                   GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null",
                   GIT_TERMINAL_PROMPT="0", GIT_ALLOW_PROTOCOL="https",
                   GH_CONFIG_DIR=temp + "/gh", GH_NO_UPDATE_NOTIFIER="1", GH_PROMPT_DISABLED="1")

        def run(*args, timeout=90):
            return subprocess.check_output(args, env=env, cwd=root, stdin=subprocess.DEVNULL,
                                           timeout=timeout, text=True).strip()

        print("Checking GitHub build provenance for Prism " + version, flush=True)
        url = f"https://api.github.com/repos/{REPO}/attestations/sha256:{digest}"
        records = json.loads(run("/usr/bin/curl", "-q", "-fsS", "--max-time", "25", "--retry", "2",
                                 "--max-filesize", "5000000", url)).get("attestations")
        if not records:
            sys.exit("No build attestation found for this Prism release.")
        bundles = root / "attestations.jsonl"
        bundles.write_text("".join(json.dumps(item["bundle"]) + "\n" for item in records))
        artifact = root / "latest.json"
        artifact.write_bytes(data)

        # Fetch the tag without checking out any files. An annotated tag and its
        # underlying commit have different object IDs. Verify the commit itself.
        checkout = root / "repo"
        git = ["/usr/bin/git", "-c", "core.hooksPath=/dev/null", "-c", "fetch.fsckObjects=true"]
        run(*git, "init", "-q", "--template=", checkout)
        git.extend(["-C", checkout])
        run(*git, "fetch", "-q", "--no-tags", "--depth=1", "--no-recurse-submodules",
            f"https://github.com/{REPO}.git", ref, timeout=180)
        commit = run(*git, "rev-parse", "--verify", "FETCH_HEAD^{commit}")
        if not re.fullmatch("[0-9a-f]{40}", commit):
            sys.exit("Invalid Prism release commit.")
        ids = run(gh, "attestation", "verify", artifact, "--bundle", bundles, "--hostname", "github.com",
                  "--repo", REPO, "--signer-workflow", WORKFLOW, "--source-ref", ref,
                  "--source-digest", commit, "--deny-self-hosted-runners", "--format", "json",
                  "--jq", ".[].verificationResult.signature.certificate.sourceRepositoryIdentifier")
        if set(ids.splitlines()) != {REPO_ID}:
            sys.exit("The verified signing certificate does not match Prism’s repository.")
        run(*git, "checkout", "-q", "--detach", commit)
        info = json.loads((checkout / "app/src-tauri/tauri.conf.json").read_bytes())
        if info.get("version") != version or info.get("identifier") != "dev.prism.manager":
            sys.exit("The source does not match the Prism release.")
        if run(*git, "rev-parse", "HEAD") != commit or run(*git, "status", "--porcelain"):
            sys.exit("The verified source checkout changed.")
        checkout.rename(dest)
        print("Verified Prism commit " + commit, flush=True)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("Usage: verify_source.py SCRATCH VERSION LATEST_JSON")
    try:
        verify(Path(sys.argv[1]).resolve(), sys.argv[2], Path(sys.argv[3]))
    except subprocess.TimeoutExpired:
        sys.exit("Prism source verification timed out. Check your connection and try again.")
    except subprocess.CalledProcessError as error:
        if error.cmd[0] == "/usr/bin/curl":
            sys.exit("GitHub could not provide the build attestation for this release. Try again later.")
        if error.cmd[0] == "/usr/bin/git":
            sys.exit("Git could not fetch or check out the Prism release tag.")
        sys.exit("GitHub CLI could not verify Prism’s release workflow, tag and commit.")
    except (OSError, ValueError, TypeError, KeyError, AttributeError) as error:
        sys.exit(f"Could not verify Prism source. {error}")
