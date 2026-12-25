"""Sign and notarize a Glide release on macOS. Secrets stay in Keychain."""
import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import time

REPO = Path(__file__).resolve().parents[1]


# The official Glide release belongs to the pinned individual team.
TEAM = "ZABZ6T3ZCL"


def require_team(team):
    if team != TEAM:
        raise ValueError("Unexpected signing team")


def run(*args, **options):
    subprocess.run(args, check=True, **options)


def identity(app):
    return plistlib.loads((app / "Contents/Info.plist").read_bytes())


def check_audio_input(app):
    # Inspect the signed executable. The source plist alone cannot prove
    # the entitlement survived distribution signing.
    raw = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app],
                                  stderr=subprocess.DEVNULL)
    if not raw or plistlib.loads(raw).get("com.apple.security.device.audio-input") is not True:
        raise RuntimeError("Glide is missing the audio input entitlement")


def archive(app, root, team):
    require_team(team)
    info = identity(app)
    details = subprocess.check_output(["codesign", "-dv", "--verbose=4", app],
                                      stderr=subprocess.STDOUT, text=True)
    if f"TeamIdentifier={TEAM}\n" not in details or "(runtime)" not in details:
        raise RuntimeError("Archive must use the individual team and hardened runtime")
    check_audio_input(app)
    bundle = root / "Glide.xcarchive"
    target = bundle / "Products/Applications/Glide.app"
    target.parent.mkdir(parents=True)
    shutil.move(app, target)
    details = dict(ApplicationPath="Applications/Glide.app", Architectures=["arm64"], Team=team,
                   SigningIdentity="Apple Development")
    for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString"):
        details[key] = info[key]
    metadata = dict(ArchiveVersion=2, Name="Glide", SchemeName="Glide",
                    CreationDate=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
                    ApplicationProperties=details)
    (bundle / "Info.plist").write_bytes(plistlib.dumps(metadata))
    options = dict(method="developer-id", destination="upload", teamID=team,
                   signingStyle="automatic", manageAppVersionAndBuildNumber=False)
    config = root / "ExportOptions.plist"
    config.write_bytes(plistlib.dumps(options))
    run("xcodebuild", "-exportArchive", "-archivePath", bundle, "-exportOptionsPlist", config,
        "-exportPath", root / "upload", "-allowProvisioningUpdates", timeout=600)
    return bundle


def validate(app, team, version, build):
    require_team(team)
    info = identity(app)
    if (info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (
            "org.glideapp.mac", version, build):
        raise RuntimeError("Unexpected bundle or version")
    run("codesign", "--verify", "--strict", "--deep", app)
    details = subprocess.check_output(["codesign", "-dv", "--verbose=4", app],
                                      stderr=subprocess.STDOUT, text=True)
    if not all(x in details for x in ("Authority=Developer ID Application:", "TeamIdentifier="+team+"\n",
                                      "(runtime)", "Timestamp=")):
        raise RuntimeError("Expected timestamped Developer ID Application signature and hardened runtime")
    check_audio_input(app)
    run("xcrun", "stapler", "validate", app)
    assessment = subprocess.check_output(["spctl", "--assess", "--type", "execute", "--verbose=4", app],
                                         stderr=subprocess.STDOUT, text=True)
    if "source=Notarized Developer ID" not in assessment:
        raise RuntimeError(assessment)


def package(root, app, team, version, build):
    validate(app, team, version, build)
    name = f"Glide-{version}-arm64.zip"
    path = root / name
    if path.exists():
        raise FileExistsError(path)
    run("ditto", "-c", "-k", "--keepParent", "--sequesterRsrc", app, path)
    sha = hashlib.sha256(path.read_bytes()).hexdigest()
    (root / "SHA256SUMS").write_text(f"{sha}  {name}\n")
    return sha


def archive_identity():
    prefix = "Apple Development:"
    listing = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
    matches = []
    for fingerprint, name in re.findall(r'([0-9A-Fa-f]{40}) "([^"]+)"', listing):
        if not name.startswith(prefix):
            continue
        cert = subprocess.check_output(["security", "find-certificate", "-c", name, "-p"])
        subject = subprocess.check_output(["openssl", "x509", "-noout", "-subject", "-fingerprint",
                                            "-sha1", "-nameopt", "RFC2253"], input=cert).decode()
        if (re.search(r"(?:^|,)OU=" + TEAM + r"(?:,|$)", subject, re.M)
                and fingerprint.upper() in subject.replace(":", "").upper()):
            matches.append(fingerprint)
    if len(matches) != 1:
        raise RuntimeError(f"Expected one valid {prefix} identity on team {TEAM}")
    return matches[0]


def sign_and_submit(source, root):
    common = dict(os.environ, GLIDE_OUTPUT=str(root / "build"), GLIDE_DEBUG_BUILD="0",
                  SIGN_IDENTITY=archive_identity(), GLIDE_SIGNING_MODE="archive")
    run("bash", source / "build.sh", env=common)
    app = root / "build/Glide.app"
    return archive(app, root, TEAM)


def export_accepted(root, timeout=900):
    bundle = root / "Glide.xcarchive"
    metadata = plistlib.loads((bundle / "Info.plist").read_bytes())
    upload = metadata["Distributions"][-1]
    require_team(upload["teamID"])
    if upload["uploadDestination"] != "Developer ID" or upload["uploadEvent"]["state"] != "success":
        raise RuntimeError("No successful Developer ID submission")
    deadline = time.monotonic() + timeout
    target = root / "export"
    while not (target / "Glide.app").exists():
        result = subprocess.run(["xcodebuild", "-exportNotarizedApp", "-archivePath", bundle,
                                 "-exportPath", target], capture_output=True, text=True, timeout=180)
        if result.returncode == 0:
            break
        message = result.stdout + result.stderr
        if "is processing and not ready" not in message:
            raise RuntimeError(message)
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Apple is still processing {bundle}. Resume this release without uploading again.")
        time.sleep(15)
    return target / "Glide.app"
