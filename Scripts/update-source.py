#!/usr/bin/env python3
import datetime
import json
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
project = (root / "PancakeRestore.xcodeproj" / "project.pbxproj").read_text()
version = re.search(r"MARKETING_VERSION = ([^;]+);", project).group(1).strip()
build = re.search(r"CURRENT_PROJECT_VERSION = ([^;]+);", project).group(1).strip()
minimum = re.search(r"IPHONEOS_DEPLOYMENT_TARGET = ([^;]+);", project).group(1).strip()

ipa = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "PancakeRestore.ipa"
if not ipa.is_file():
    sys.exit(f"error: {ipa} not found, run Scripts/make-ipa.sh first")

notes = ""
changelog = root / "CHANGELOG.md"
if changelog.is_file():
    match = re.search(rf"^## {re.escape(version)}\n(.*?)(?=^## |\Z)", changelog.read_text(), re.S | re.M)
    if match:
        notes = match.group(1).strip()

source_path = root / "apps.json"
source = json.loads(source_path.read_text())
app = source["apps"][0]
entry = {
    "version": version,
    "buildVersion": build,
    "date": datetime.date.today().isoformat(),
    "localizedDescription": notes,
    "downloadURL": f"https://github.com/alishat0/PancakeRestore/releases/download/v{version}/PancakeRestore.ipa",
    "size": ipa.stat().st_size,
    "minOSVersion": minimum,
}
app["versions"] = [entry] + [v for v in app["versions"] if v["version"] != version]
source_path.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")
print(f"apps.json: {version} ({build}), {entry['size']} bytes, iOS {minimum}+")
