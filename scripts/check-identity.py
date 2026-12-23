#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Compares what Xcode and Gradle really produce for the default brand with tests/fixtures/identity-default.json.

It never reads the brand folder or the generated files: an update keeps the user's data only when these values stay.

  check-identity.py ios [--root <checkout>] [--app <path to Workdeck.app>]   needs a generated project
  check-identity.py android <cn|intl> <file.apk>
  check-identity.py ios-session       the keychain queries with which the app saves, reads and deletes the sign-in
  check-identity.py ios-must-fail     changes the bundle id, then the keychain name, in a copy; both have to be noticed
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


# Around the SessionStore of the app: what it needs from other files, and recorders in place of the keychain.
HARNESS_BEFORE = """import Foundation
import Security
import os
struct ContractLocale { let code: String, wireCode: String, nativeName: String, englishName: String, dir: String }
enum AccountCarry { static func setSession(_ value: String?) {} }
struct SessionSaveError: Error { let status: OSStatus }
let sessionLog = Logger()
"""
HARNESS_AFTER = """
@main enum Harness {
    static func show(_ what: String, _ q: CFDictionary) {
        let d = q as! [String: Any]
        print(what, d[kSecAttrService as String] as? String ?? "-", d[kSecAttrAccount as String] as? String ?? "-", separator: "\\t")
    }
    static func main() throws {
        SessionStore.addItem = { show("save", $0); return errSecSuccess }
        SessionStore.copyItem = { q, out in show("read", q); out.pointee = Data("value".utf8) as CFData; return errSecSuccess }
        SessionStore.deleteItem = { show("delete", $0); return errSecSuccess }
        try SessionStore.save("value")
        guard SessionStore.current == "value" else { fatalError("the saved session was not read") }
    }
}
"""


def check_ios_session(root):
    """Compiles SessionStore as it stands in Backend.swift and looks at the queries it really sends."""
    source = (root / "ios/Sources/Services/Backend.swift").read_text(encoding="utf-8")
    store = re.search(r"^enum SessionStore \{.*?^\}", source, re.S | re.M)
    if not store:
        return ["Backend.swift has no SessionStore"]
    with tempfile.TemporaryDirectory() as folder:
        main = Path(folder) / "Harness.swift"
        main.write_text(HARNESS_BEFORE + store[0] + HARNESS_AFTER, encoding="utf-8")
        subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", "-o", f"{folder}/harness", str(main), str(root / "ios/Generated/Brand.swift")], check=True)
        lines = subprocess.check_output([f"{folder}/harness"], text=True).splitlines()
    problems = []
    for what in ("save", "read", "delete"):
        seen = [line.split("\t")[1:] for line in lines if line.startswith(what + "\t")]
        problems += [f"no {what} query"] if not seen else []
        for service, account in seen:
            problems += differences(f"sign-in, {what} query,", EXPECTED["iosSession"], {"service": service, "account": account})
    return problems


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
        missed = [] if any("example.scratch.app" in p for p in noticed) else ["a changed bundle id was not noticed"]

        backend = copy / "ios/Sources/Services/Backend.swift"
        text = backend.read_text(encoding="utf-8")
        line = "    private static let service = ContractBrand.keychainService\n"
        if text.count(line) != 1:
            return missed + ["Backend.swift no longer has the line this test changes"]
        backend.write_text(text.replace(line, line.rstrip("\n") + ' + ".v2"\n'), encoding="utf-8")
        for what in ("save", "read", "delete"):
            if not any(what in p and "session.v2" in p for p in check_ios_session(copy)):
                missed.append(f"a changed keychain name in the {what} query was not noticed")
    return missed


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    ios = commands.add_parser("ios")
    ios.add_argument("--root", type=Path, default=ROOT)
    ios.add_argument("--app")
    android = commands.add_parser("android")
    android.add_argument("edition", choices=["cn", "intl"])
    android.add_argument("apk")
    commands.add_parser("ios-session")
    commands.add_parser("ios-must-fail")
    args = parser.parse_args()
    if args.command == "ios":
        problems = check_ios(args.root, args.app)
    elif args.command == "android":
        problems = differences(args.edition, EXPECTED["android"][args.edition], read_apk(args.apk))
    elif args.command == "ios-session":
        problems = check_ios_session(ROOT)
    else:
        problems = ios_must_fail()
    for problem in problems:
        print("✗", problem)
    print(f"{args.command}: {'failed' if problems else 'the build matches the published apps' if args.command != 'ios-must-fail' else 'a changed bundle id and a changed keychain name are noticed'}")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
