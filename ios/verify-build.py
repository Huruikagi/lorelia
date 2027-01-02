"""Check the actual device app, both before signing and after IPA export."""
import os
from pathlib import Path
import plistlib
import re
import sys

with open(sys.argv[1], "rb") as source:
    app = plistlib.load(source)

if app.get("CFBundleIdentifier") != "com.huruikagi.lorelia" or app.get("UIDeviceFamily") != [1]:
    sys.exit("Expected an iPhone-only Lorelia app.")

sdk = app.get("DTSDKName", "")
minimum = app.get("MinimumOSVersion")
print(f"Built {app['CFBundleShortVersionString']} with {sdk}, minimum iOS {minimum}")
match = re.fullmatch(r"iphoneos(\d+)(?:\.\d+)*", sdk)
if not match or int(match[1]) < 27:
    sys.exit("Expected an iPhoneOS 27 or newer SDK.")
if minimum != "17.4":
    sys.exit("Expected the iOS 17.4 deployment target.")

binary = Path(sys.argv[1]).with_name(app["CFBundleExecutable"]).read_bytes()
enabled = os.environ.get("LORELIA_FEATURES") == "LORELIA_DEBRIEF"
if any((key in binary) != enabled for key in (b"lorelia.debrief.mode.", b"lorelia.debrief.targets.")):
    sys.exit("Unexpected AI debrief feature in device binary.")
print("AI debrief compiled:", enabled)
