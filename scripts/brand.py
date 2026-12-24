# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Values of the brand (AWD_BRAND_DIR, else the default brand) for the build and store scripts.

Importing this module writes the generated files, including the store texts, so they always match the brand.
Command line, for shell scripts: python3 scripts/brand.py ios.bundleId
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
subprocess.run(["node", str(ROOT / "contract/tools/gen.mjs"), "--brand"], check=True, stdout=subprocess.DEVNULL)


def _properties(path):
    lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    return dict(line.split("=", 1) for line in lines if "=" in line and not line.startswith("#"))


_ios = ROOT / "ios/Generated/ios.json"
ios = json.loads(_ios.read_text(encoding="utf-8")) if _ios.exists() else {}
android = _properties(ROOT / "android/generated/brand.properties")


def need(group, key):
    """The value, or a message that names the missing key."""
    value = {"ios": ios, "android": android}[group].get(key)
    if not value:
        sys.exit(f"The brand folder has no value for ids.{group}.{key} in brand.json")
    return value


if __name__ == "__main__":
    print(need(*sys.argv[1].split(".")))
