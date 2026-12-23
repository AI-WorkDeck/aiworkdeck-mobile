#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Compares what Xcode and Gradle really produce for the default brand with tests/fixtures/identity-default.json.

It never reads the brand folder or the generated files: an update keeps the user's data only when these values stay.

  check-identity.py ios [--root <checkout>] [--app <path to Workdeck.app>]   needs a generated project
  check-identity.py android <cn|intl> <file.apk>
  check-identity.py ios-must-fail     changes the bundle id in a copy of project.yml; the check has to notice
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
EXPECTED = json.loads((ROOT / "tests/fixtures/identity-default.json").read_text(encoding="utf-8"))


def differences(name, expected, actual):
    return [f"{name} {key}: expected {want!r}, the build has {actual.get(key)!r}"
            for key, want in expected.items() if actual.get(key) != want]


def ios_settings(root):
    """Release settings as Xcode resolves them, per target."""
    out = {}
    for target in EXPECTED["ios"]:
        text = subprocess.check_output(["xcodebuild", "-showBuildSettings", "-json", "-project", str(root / "ios/Workdeck.xcodeproj"),
                                        "-target", target, "-configuration", "Release"], text=True, stderr=subprocess.DEVNULL)
        out[target] = json.loads(text)[0]["buildSettings"]
    return out


def check_ios(root, app=None):
    found = ios_settings(root)
    problems = [p for target, want in EXPECTED["ios"].items() for p in differences(target, want, found[target])]
    if app:
        for part, want in EXPECTED["iosPlists"].items():
            problems += differences(part or "app", want, plistlib.loads((Path(app) / part / "Info.plist").read_bytes()))
    return problems


def aapt2():
    tools = sorted(Path(os.environ["ANDROID_HOME"]).glob("build-tools/*/aapt2"))
    if not tools:
        sys.exit("no build-tools in ANDROID_HOME")
    return str(tools[-1])


def read_apk(apk):
    badging = subprocess.check_output([aapt2(), "dump", "badging", apk], text=True)
    tree = subprocess.check_output([aapt2(), "dump", "xmltree", "--file", "AndroidManifest.xml", apk], text=True)
    parts = [dict(re.findall(r':(name|exported|authorities)\(0x[0-9a-f]+\)=(?:"([^"]*)"|)', block))
             | ({"exported": "true"} if re.search(r":exported\(0x[0-9a-f]+\)=true", block) else {})
             for block in re.split(r"\n\s*E: ", tree)]
    return {
        "package": re.search(r"^package: name='([^']*)'", badging, re.M)[1],
        "labels": sorted(set(re.findall(r"^application-label(?:-[^:]+)?:'([^']*)'", badging, re.M))),
        "authorities": sorted(p["authorities"] for p in parts if p.get("authorities")),
        "wechatCallback": [p["name"] for p in parts if p.get("name", "").endswith(".wxapi.WXPayEntryActivity") and p.get("exported") == "true"],
        "launcher": re.search(r"^launchable-activity: name='([^']*)'", badging, re.M)[1],
    }


def ios_must_fail():
    with tempfile.TemporaryDirectory() as folder:
        copy = Path(folder) / "copy"
        shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns(".git", "node_modules", "android", "docs", "build", "DerivedData", "*.xcodeproj", ".venv", "third_party"))
        shutil.copytree(ROOT / "third_party", copy / "third_party")
        spec = copy / "ios/project.yml"
        text = spec.read_text(encoding="utf-8")
        changed = text.replace("PRODUCT_BUNDLE_IDENTIFIER: $(BRAND_BUNDLE_ID)\n", "PRODUCT_BUNDLE_IDENTIFIER: example.scratch.app\n")
        if changed == text:
            return ["project.yml no longer has the line this test changes"]
        spec.write_text(changed, encoding="utf-8")
        subprocess.run(["xcodegen", "generate", "--quiet"], cwd=copy / "ios", check=True)
        noticed = check_ios(copy)
    return [] if any("example.scratch.app" in p for p in noticed) else ["a changed bundle id was not noticed"]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    ios = commands.add_parser("ios")
    ios.add_argument("--root", type=Path, default=ROOT)
    ios.add_argument("--app")
    android = commands.add_parser("android")
    android.add_argument("edition", choices=["cn", "intl"])
    android.add_argument("apk")
    commands.add_parser("ios-must-fail")
    args = parser.parse_args()
    if args.command == "ios":
        problems = check_ios(args.root, args.app)
    elif args.command == "android":
        problems = differences(args.edition, EXPECTED["android"][args.edition], read_apk(args.apk))
    else:
        problems = ios_must_fail()
    for problem in problems:
        print("✗", problem)
    print(f"{args.command}: {'failed' if problems else 'the build matches the published apps' if args.command != 'ios-must-fail' else 'a changed bundle id is noticed'}")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
