#!/usr/bin/env bash
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"
exec python3 - "$@" <<'PY'
import argparse
from copy import copy
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit
from urllib.request import Request, urlopen
from zipfile import BadZipFile, ZipFile


VERSION = re.compile(r"v(\d+(?:\.\d+){2,3})-(?:(\d+)-)?(\d{8})")
ARTIFACTS = {
    "crossdesk-win-x64": ".exe",
    "crossdesk-win-x64-portable": ".zip",
    "crossdesk-macos-arm64": ".pkg",
    "crossdesk-macos-x64": ".pkg",
    "crossdesk-linux-amd64": ".deb",
    "crossdesk-linux-arm64": ".deb",
    "crossdesk-android-arm64-unsigned": ".apk",
    "crossdesk-ios-arm64-unsigned": (".ipa", ".zip"),
}
LOCAL_TOOLS = Path("/config/.local/android-build-tools/android-16")
SIGNING = Path("/config/.local/crossdesk-signing")
DIST = Path("fnos/dist/clients")


def request(url, password):
    req = Request(url, headers={"Accept": "application/vnd.github+json"})
    # GitHub redirects artifact downloads to temporary storage URLs.
    req.add_unredirected_header("Authorization", f"Bearer {password}")
    return urlopen(req, timeout=120)


def github():
    remote = subprocess.check_output(["git", "remote", "get-url", "github_2008"], text=True).strip()
    parsed = urlsplit(remote)
    repo = parsed.path.removesuffix(".git").strip("/")
    if parsed.scheme != "https" or parsed.hostname != "github.com" or not re.fullmatch(r"[\w.-]+/[\w.-]+", repo):
        raise ValueError("github_2008 must point to an HTTPS GitHub repository")
    result = subprocess.check_output(
        ["git", "credential", "fill"], input=f"url={remote}\n\n", text=True,
        env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
    )
    auth = dict(line.split("=", 1) for line in result.splitlines() if "=" in line)
    return f"https://api.github.com/repos/{repo}/actions", auth["password"]


def artifact_index(run_url, password):
    with request(run_url, password) as response:
        run = json.load(response)
    if run["path"] != ".github/workflows/build.yml" or run["conclusion"] != "success":
        raise ValueError("run must be a successful build.yml run")
    page = 1
    while True:
        with request(f"{run_url}/artifacts?per_page=100&page={page}", password) as response:
            artifacts = json.load(response)["artifacts"]
        yield from (artifact for artifact in artifacts if not artifact["expired"])
        if len(artifacts) < 100:
            return
        page += 1


def download(api, artifact, password, directory, extensions):
    directory.mkdir()
    archive = directory / "artifact.zip"
    with request(f"{api}/artifacts/{artifact['id']}/zip", password) as response, archive.open("wb") as out:
        shutil.copyfileobj(response, out)
    files = []
    with ZipFile(archive) as source:
        for entry in source.infolist():
            filename = PurePosixPath(entry.filename).name
            if entry.is_dir() or not filename.endswith(extensions):
                continue
            file = directory / filename
            with source.open(entry) as data, file.open("xb") as out:
                shutil.copyfileobj(data, out)
            files.append(file)
    if not files:
        raise ValueError(f"No package found in {artifact['name']}")
    return files


def sign_android(source, target):
    zipalign = LOCAL_TOOLS / "zipalign"
    apksigner = LOCAL_TOOLS / "apksigner"
    aligned = source.with_name("aligned.apk")
    subprocess.run([zipalign, "-P", "16", "4", source, aligned], check=True)
    subprocess.run([
        apksigner, "sign", "--ks", SIGNING / "android.p12", "--ks-key-alias", "crossdesk",
        "--ks-pass", f"file:{SIGNING / 'android.pass'}", "--v4-signing-enabled", "false",
        "--out", target, aligned,
    ], check=True)
    subprocess.run([apksigner, "verify", target], check=True)
    subprocess.run([zipalign, "-c", "-P", "16", "4", target], check=True)


def package_ios(source, target):
    with ZipFile(source) as bundle:
        app_roots = [
            PurePosixPath(name).parent for name in bundle.namelist()
            if PurePosixPath(name).parts[-2:] == ("CrossDeskMobile.app", "Info.plist")
        ]
        if len(app_roots) != 1:
            raise ValueError("Expected one CrossDeskMobile.app in the unsigned iOS archive")
        root = app_roots[0]
        with ZipFile(target, "w") as ipa:
            for entry in bundle.infolist():
                path = PurePosixPath(entry.filename)
                if not path.is_relative_to(root):
                    continue
                app_path = path.relative_to(root)
                if ".." in app_path.parts:
                    raise ValueError("Invalid path in iOS app bundle")
                destination = copy(entry)
                destination.filename = str(PurePosixPath("Payload/CrossDesk.app") / app_path)
                if entry.is_dir():
                    destination.filename += "/"
                with bundle.open(entry) as data, ipa.open(destination, "w") as out:
                    shutil.copyfileobj(data, out)


def version_key(directory):
    match = VERSION.fullmatch(directory.name)
    base, patch, date = match.groups()
    return (date, tuple(map(int, base.split("."))), int(patch or 0))


def collect(run_id, version):
    target = DIST / version
    versions = [
        path for path in DIST.iterdir()
        if path.is_dir() and not path.is_symlink() and VERSION.fullmatch(path.name)
    ]
    versions = sorted([*versions, target], key=version_key, reverse=True)
    if target not in versions[:2]:
        raise ValueError(f"{version} is older than the two versions kept in {DIST}")

    api, password = github()
    artifacts = list(artifact_index(f"{api}/runs/{run_id}", password))
    with tempfile.TemporaryDirectory(prefix=".collect-", dir=DIST) as work:
        work = Path(work)
        staging = work / "packages"
        staging.mkdir()
        for prefix, extensions in ARTIFACTS.items():
            if "-unsigned" in prefix:
                # Mobile workflows derive their own app versions.
                matches = [a for a in artifacts if a["name"].startswith(prefix + "-v")]
            else:
                matches = [a for a in artifacts if a["name"] == f"{prefix}-{version}"]
            if len(matches) != 1:
                raise ValueError(f"Expected one artifact for {prefix}, found {len(matches)}")
            print(f"Collecting {matches[0]['name']}", flush=True)
            for file in download(api, matches[0], password, work / prefix, extensions):
                if prefix == "crossdesk-android-arm64-unsigned":
                    sign_android(file, staging / file.name.replace("-unsigned-", "-signed-"))
                else:
                    shutil.copy2(file, staging / file.name)
                    if prefix == "crossdesk-ios-arm64-unsigned" and file.suffix == ".zip":
                        package_ios(file, staging / file.with_suffix(".ipa").name)

        # The upstream workflow only packages Linux clients as deb; repack them as rpm.
        subprocess.run(["bash", "fnos/scripts/pack-client-rpm.sh", str(staging)], check=True)

        checksums = []
        for file in sorted(staging.iterdir()):
            with file.open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            checksums.append(f"{digest}  {file.name}\n")
        (staging / "SHA256SUMS").write_text("".join(checksums))
        staging.rename(target)
    for obsolete in versions[2:]:
        shutil.rmtree(obsolete)
        print(f"Removed {obsolete}")
    print(f"Collected {DIST / version}")


parser = argparse.ArgumentParser(prog="collect-clients.sh", description="Collect desktop and mobile packages for a GitHub Actions run")
parser.add_argument("run_id", type=int)
parser.add_argument("version", help="desktop artifact version, e.g. v1.7.8-2-20261203")
args = parser.parse_args()
if args.run_id <= 0 or not VERSION.fullmatch(args.version):
    parser.error("expected a positive run ID and a desktop artifact version")
try:
    DIST.mkdir(parents=True, exist_ok=True)
    with (DIST / ".collect.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if (DIST / args.version).exists():
            raise ValueError(f"Packages already exist at {DIST / args.version}")
        collect(args.run_id, args.version)
except (ValueError, OSError, KeyError, BadZipFile, subprocess.CalledProcessError) as error:
    if isinstance(error, subprocess.CalledProcessError):
        # A failed command may contain credential helper or signing arguments.
        print(f"Collection command failed (exit {error.returncode})", file=sys.stderr)
    else:
        print(f"Collection failed: {error}", file=sys.stderr)
    sys.exit(1)
PY
