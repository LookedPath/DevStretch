"""CalVer and Sparkle release metadata. Run from the repository root."""
import base64
import os
from pathlib import Path
import plistlib
import re
import sys
import xml.etree.ElementTree as ET
from urllib.parse import urlparse


def version(tag):
    match = re.fullmatch(r"v([1-9][0-9]{3})\.(0[1-9]|1[0-2])\.([1-9][0-9]?)", tag)
    if not match:
        raise ValueError("Expected vYYYY.MM.N (N = 1 to 99)")
    year, month, revision = match.groups()
    # Numeric components satisfy CFBundleVersion's 4.2.2 digit limits.
    return tag[1:], f"{year}.{int(month)}.{revision}"


def validate_next(tag, latest=""):
    year, month, revision = map(int, version(tag)[1].split("."))
    expected = 1
    if latest:
        prev_year, prev_month, prev_revision = map(int, version(latest)[1].split("."))
        if (year, month) < (prev_year, prev_month):
            raise ValueError(f"Release month precedes {latest}")
        if (year, month) == (prev_year, prev_month):
            expected = prev_revision + 1
    if expected > 99:
        raise ValueError("Monthly build limit reached")
    if revision != expected:
        raise ValueError(f"Expected v{year}.{month:02d}.{expected}")


def metadata(env):
    tag = env.get("RELEASE_TAG")
    display, build = version(tag) if tag else ("0.0", "1")
    info = plistlib.loads(Path("DevStretch/Info.plist").read_bytes())
    info.update(CFBundleDevelopmentRegion="en", CFBundleExecutable="DevStretch",
                CFBundleIdentifier="com.devstretch.app", CFBundleName="DevStretch",
                CFBundleShortVersionString=display, CFBundleVersion=build,
                LSMinimumSystemVersion="14.0")
    if tag:
        key = env["SPARKLE_PUBLIC_KEY"].strip()
        repo = env["GITHUB_REPOSITORY"]
        url = env["SPARKLE_FEED_URL"]
        if len(base64.b64decode(key, validate=True)) != 32:
            raise ValueError("Expected a base64-encoded Sparkle public key")
        if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo, re.ASCII):
            raise ValueError("Invalid GitHub repository")
        parsed = urlparse(url)
        if parsed.scheme != "https" or not parsed.hostname or not url.endswith("/appcast.xml"):
            raise ValueError("Expected an HTTPS appcast URL")
        info.update(SUPublicEDKey=key, SUFeedURL=url, DevStretchRepository=f"https://github.com/{repo}")
    else:
        for field in ("SUPublicEDKey", "SUFeedURL", "DevStretchRepository"):
            del info[field]
    return info


def verify_feed(path, env):
    info = metadata(env)
    channel = ET.parse(path).find("channel")
    sparkle = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
    items = channel.findall("item")
    if len(items) != 1 or channel.findtext(sparkle + "bundleIdentifier") != info["CFBundleIdentifier"]:
        raise ValueError("Unexpected appcast entries or bundle ID")
    enclosure = items[0].find("enclosure")
    tag = env["RELEASE_TAG"]
    archive = path.parent / f"DevStretch-{tag}.zip"
    expected = f"{info['DevStretchRepository']}/releases/download/{tag}/{archive.name}"
    if (items[0].findtext(sparkle + "version") != info["CFBundleVersion"]
            or items[0].findtext(sparkle + "shortVersionString") != info["CFBundleShortVersionString"]
            or enclosure.get("url") != expected
            or int(enclosure.get("length")) != archive.stat().st_size
            or not enclosure.get(sparkle + "edSignature")):
        raise ValueError("Invalid archive URL, version, size or signature")
    print(enclosure.get(sparkle + "edSignature"))


if __name__ == "__main__":
    command, value, *extra = sys.argv[1:]
    if command == "validate":
        version(value)
        if extra:
            validate_next(value, extra[0])
    elif command == "plist":
        Path(value).write_bytes(plistlib.dumps(metadata(os.environ)))
    elif command == "verify":
        verify_feed(Path(value), os.environ)
    else:
        sys.exit("Unknown command")
