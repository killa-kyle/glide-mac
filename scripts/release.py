"""Run the official macOS release from a clean checkout. See RELEASING.md."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

from appcast import sign_feed
from notarize import REPO, TEAM, export_accepted, package, run, sign_and_submit, validate

PROJECT = "killa-kyle/glide-mac"
BASE = f"https://github.com/{PROJECT}/releases"


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def extract(repo, root, *paths):
    with subprocess.Popen(["git", "-C", repo, "archive", "HEAD", *paths], stdout=subprocess.PIPE) as git:
        run("tar", "-xf", "-", "-C", root, stdin=git.stdout)
        if git.wait():
            raise RuntimeError("Could not export source")


def update_links(version, sha):
    name = f"Glide-{version}-arm64.zip"
    tag = f"v{version}"
    link = f"{BASE}/download/{tag}/{name}"
    notes = f"{BASE}/tag/{tag}"
    start, end = "<!-- glide-release-verification -->", "<!-- /glide-release-verification -->"
    changes = {}
    for file in ("README.md", "docs/index.html"):
        path = Path(file)
        text = path.read_text()
        if file == "README.md":
            if text.count(start) != 1 or text.count(end) != 1:
                raise RuntimeError("Missing release verification markers")
            text = text[:text.index(start)] + f"""{start}
<details><summary>Verify the download</summary>

**SHA-256** · `{name}`

`{sha}`

</details>
""" + text[text.index(end):]
            text = re.sub(r"\[Download Glide [\d.]+ for Apple silicon\]", f"[Download Glide {version} for Apple silicon]", text)
            text = re.sub(r"^This preview hasn’t been notarized.*$", "Signed and notarized.", text, flags=re.M)
        else:
            text = re.sub(r'Apple hasn’t notarized this preview\..*?before opening it\.',
                          "Signed and notarized.", text)
        text = re.sub(re.escape(BASE) + r"/download/v[\d.]+/Glide-[\d.]+-arm64\.zip", link, text)
        text = re.sub(re.escape(BASE) + r"/tag/v[\d.]+", notes, text)
        if link not in text or notes not in text or "hasn’t been notarized" in text or "hasn’t notarized" in text:
            raise RuntimeError(f"Verify release links in {file}")
        changes[path] = text
    return changes


def clean_head():
    if output("git", "branch", "--show-current") != "main" or output("git", "status", "--porcelain"):
        raise RuntimeError("Use a clean main checkout with the pinned GlideKit submodule")
    return output("git", "rev-parse", "HEAD")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="Dedicated output directory for this version")
    parser.add_argument("--publish", action="store_true", help="Publish verified assets and push download links")
    args = parser.parse_args()
    os.chdir(REPO)
    revision = clean_head()
    info = plistlib.loads(Path("Info.plist").read_bytes())
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not build.isdigit():
        raise ValueError("Invalid release version")
    section = Path("CHANGELOG.md").read_text().split("\n## ")[1]
    if not section.startswith(version+"\n"):
        raise ValueError("Add this version to CHANGELOG.md first")
    tag = "v"+version
    root = args.root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    tmp = root / "tmp"
    tmp.mkdir(exist_ok=True)
    os.environ["TMPDIR"] = str(tmp)
    os.environ.setdefault("GLIDE_MODULE_CACHE", str(root / "modules"))
    marker = root / "revision"
    if not marker.exists():
        if any(p != tmp for p in root.iterdir()):
            raise RuntimeError("Choose an empty release directory")
        marker.write_text(revision)
        source = root / "src"
        source.mkdir()
        extract(REPO, source, "Sources", "Info.plist", "Glide.entitlements", "art", "build.sh", "scripts/sparkle.sh")
        kit = source / "Packages/GlideKit"
        kit.mkdir(parents=True, exist_ok=True)
        extract(REPO / "Packages/GlideKit", kit, "Sources")
        sign_and_submit(source, root)
    if marker.read_text().strip() != revision:
        raise RuntimeError("Archive belongs to another revision")
    app = export_accepted(root)
    name = f"Glide-{version}-arm64.zip"
    path = root / name
    if not path.exists():
        package(root, app, TEAM, version, build)
    sha = hashlib.sha256(path.read_bytes()).hexdigest()
    if (root / "SHA256SUMS").read_text() != f"{sha}  {name}\n":
        raise RuntimeError("ZIP checksum mismatch")
    with tempfile.TemporaryDirectory(dir=tmp) as check:
        run("ditto", "-x", "-k", path, check)
        checked = Path(check) / "Glide.app"
        validate(checked, TEAM, version, build)
        if output("diff", "-qr", app, checked):
            raise RuntimeError("ZIP differs from notarized export")
        try:
            run("bash", REPO / "Tests/check-installation.sh", checked)
            run(sys.executable, "-B", REPO / "Tests/mcp_stdio.py", checked / "Contents/MacOS/Glide")
        finally:
            # AppKit can index even a short-lived smoke-test bundle. Only
            # unregister our own temporary copy, before its directory disappears.
            ls = Path("/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                      "LaunchServices.framework/Support/lsregister")
            if ls.is_file():
                subprocess.run([ls, "-u", checked], timeout=8, check=False)
    print(f"Verified {path} ({sha})")
    if not args.publish:
        return
    if clean_head() != revision or output("gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner") != PROJECT:
        raise RuntimeError("Release target changed")
    if output("git", "ls-remote", "origin", "refs/heads/main").split()[0] != revision:
        raise RuntimeError("Push the reviewed release commit to main first")
    changes = update_links(version, sha)
    changes[Path("docs/appcast.xml")] = sign_feed(root, path, app, section.split("\n", 1)[1].strip())
    notes = root / "notes.md"
    notes.write_text(section.split("\n", 1)[1].strip() + f"""

### Installation

Download **{name}**, unzip it, and drag Glide into Applications. Requires Apple silicon and macOS 15 or later. Signed and notarized.

<!-- glide-release-verification -->
**SHA-256** · `{name}`

`{sha}`
<!-- /glide-release-verification -->
""")
    run("gh", "release", "create", tag, path, root / "SHA256SUMS", "--repo", PROJECT, "--target", revision,
        "--title", f"Glide {version} for Apple silicon", "--notes-file", notes, "--latest")
    with tempfile.TemporaryDirectory(dir=tmp) as check:
        run("gh", "release", "download", tag, "--repo", PROJECT, "--dir", check, "--pattern", name)
        if hashlib.sha256((Path(check) / name).read_bytes()).hexdigest() != sha:
            raise RuntimeError("Public ZIP differs from signed artifact")
    if clean_head() != revision:
        raise RuntimeError("Checkout changed during publication. Review links manually.")
    for file, text in changes.items():
        file.write_text(text)
    run("git", "add", "--", *changes)
    run("git", "commit", "-m", f"Point downloads to notarized Glide {version}", "--", *changes)
    run("git", "push", "origin", "HEAD:main")


if __name__ == "__main__":
    main()
