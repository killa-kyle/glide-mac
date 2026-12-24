"""Create the signed Sparkle feed from the exact notarized release archive."""
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET

NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ACCOUNT = "org.glideapp.mac"
FEED = "https://killa-kyle.github.io/glide-mac/appcast.xml"


def feed(info, size, signature, notes):
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    ET.register_namespace("sparkle", NS)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Glide for Mac"
    ET.SubElement(channel, f"{{{NS}}}bundleIdentifier").text = ACCOUNT
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Glide {version}"
    for key, value in (("version", build), ("shortVersionString", version),
                       ("minimumSystemVersion", info["LSMinimumSystemVersion"])):
        ET.SubElement(item, f"{{{NS}}}{key}").text = value
    ET.SubElement(item, "description", {f"{{{NS}}}format": "plain-text"}).text = notes
    ET.SubElement(item, "enclosure", {
        "url": f"https://github.com/killa-kyle/glide-mac/releases/download/v{version}/Glide-{version}-arm64.zip",
        "length": str(size), "type": "application/octet-stream", f"{{{NS}}}edSignature": signature,
    })
    ET.indent(rss)
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True) + b"\n"


def sign_feed(root, archive, app, notes):
    repo = Path(__file__).resolve().parents[1]
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info.get("SUFeedURL") != FEED or info["CFBundleIdentifier"] != ACCOUNT:
        raise ValueError("Unexpected update channel")
    previous = repo / "docs/appcast.xml"
    if previous.exists():
        last = ET.parse(previous).findtext(f"./channel/item/{{{NS}}}version")
        if int(info["CFBundleVersion"]) <= int(last):
            raise ValueError("Increment CFBundleVersion before publishing")
    tools = root / "signing-tools"
    subprocess.run(["bash", repo / "scripts/sparkle.sh", tools], check=True)
    def invoke(command, *args):
        return subprocess.check_output([tools / "bin" / command, "--account", ACCOUNT, *args],
                                       timeout=120, text=True).strip()
    if invoke("generate_keys", "-p") != info["SUPublicEDKey"]:
        raise ValueError("Glide update key does not match the bundled public key")
    signature = invoke("sign_update", "-p", archive)
    invoke("sign_update", "--verify", archive, signature)
    xml = root / "appcast.xml"
    xml.write_bytes(feed(info, archive.stat().st_size, signature, notes))
    invoke("sign_update", xml)
    invoke("sign_update", "--verify", xml)
    return xml.read_text()
