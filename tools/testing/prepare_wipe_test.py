#!/usr/bin/env python3
"""Prepare a copy of the app on its own iCloud container, to test Delete Everything's iCloud wipe.

Usage: python3 tools/testing/prepare_wipe_test.py /private/tmp/mirror-wipetest

Every com.lokesh.mirror identifier becomes com.lokesh.mirror.wipetest, so the copy has its own
bundle id (display name "MN Wipe"), app group, key-value store and CloudKit container
(iCloud.com.lokesh.mirror.wipetest). Debug builds use CloudKit's Development environment. The
real journal (iCloud.com.lokesh.mirror, Production) is never touched. Extensions get no
entitlements. Run with WipeTestProbe's flags (--wipeTestSeed=N, --wipeTestErase, --wipeTestReport).
"""
from pathlib import Path
import re
import subprocess
import sys

source = Path(__file__).resolve().parents[2]
destination = Path(sys.argv[1]).resolve()
if destination.exists():
    raise SystemExit('Choose a new destination; existing test projects are never overwritten.')
if not str(destination).startswith('/private/tmp/'):
    raise SystemExit('Test projects must live under /private/tmp/.')
destination.mkdir()
for name in ['mirror', 'Mac', 'Packages', 'MirrorWidgetExtension',
             'MirrorNotificationContentExtension', 'MirrorWatch', 'mirror.xcodeproj',
             'mirrorTests', 'mirrorUITests', 'MirrorWidgetExtensionExtension.entitlements']:
    subprocess.run(['cp', '-cR', str(source / name), str(destination / name)], check=True)

for root in ['mirror', 'Mac', 'MirrorWidgetExtension', 'MirrorNotificationContentExtension', 'MirrorWatch',
             'mirrorTests', 'mirrorUITests', 'mirror.xcodeproj']:
    for path in (destination / root).rglob('*'):
        if path.is_file() and path.suffix in ['.swift', '.pbxproj', '.plist', '.entitlements']:
            text = path.read_text()
            changed = text.replace('com.lokesh.mirror', 'com.lokesh.mirror.wipetest')
            if changed != text:
                path.write_text(changed)

COMMON = """\t<key>com.apple.security.application-groups</key>
\t<array>
\t\t<string>group.com.lokesh.mirror.wipetest</string>
\t</array>
\t<key>com.apple.developer.icloud-container-identifiers</key>
\t<array>
\t\t<string>iCloud.com.lokesh.mirror.wipetest</string>
\t</array>
\t<key>com.apple.developer.icloud-services</key>
\t<array>
\t\t<string>CloudKit</string>
\t</array>
\t<key>com.apple.developer.ubiquity-kvstore-identifier</key>
\t<string>$(TeamIdentifierPrefix)com.lokesh.mirror.wipetest</string>
"""
HEAD = ('<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
        '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0">\n<dict>\n')
(destination / 'mirror/mirror.entitlements').write_text(
    HEAD + COMMON + '\t<key>aps-environment</key>\n\t<string>development</string>\n</dict>\n</plist>\n')
(destination / 'Mac/mirror-macOS.entitlements').write_text(
    HEAD + '\t<key>com.apple.security.app-sandbox</key>\n\t<true/>\n'
    '\t<key>com.apple.security.network.client</key>\n\t<true/>\n' + COMMON +
    '\t<key>com.apple.developer.aps-environment</key>\n\t<string>development</string>\n</dict>\n</plist>\n')

project = destination / 'mirror.xcodeproj/project.pbxproj'
text = project.read_text()
keep = ('mirror/mirror.entitlements', '"Mac/mirror-macOS.entitlements"')
def entitlements(match):
    return match.group(0) if match.group(2).strip() in keep else f'{match.group(1)} = "";'
text = re.sub(r'(?m)^(\s*"?CODE_SIGN_ENTITLEMENTS(?:\[sdk=macosx\*\])?"?) = (.*);', entitlements, text)
text = text.replace('INFOPLIST_KEY_CFBundleDisplayName = MirrorNotes;', 'INFOPLIST_KEY_CFBundleDisplayName = "MN Wipe";')
project.write_text(text)
print('Prepared', destination)
print('App: com.lokesh.mirror.wipetest (MN Wipe); container iCloud.com.lokesh.mirror.wipetest, Development.')
