#!/usr/bin/env python3
"""Lists what `core` uses of Java that Android 8 (API 26) does not have. Its tests run on a computer and cannot tell.

First `./gradlew :core:classes`, then `tools/check-core-api.py $ANDROID_HOME`.
"""
import functools
import pathlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

LOWEST = 26
# The table leaves out what comes from a class that is not public.
HIDDEN = {("java/lang/StringBuilder", "setLength"), ("java/lang/StringBuilder", "substring")}

known = {}
for item in ET.parse(pathlib.Path(sys.argv[1]) / "platforms/android-36/data/api-versions.xml").getroot().iter("class"):
    known[item.get("name")] = int(float(item.get("since", "1"))), [(part.tag, part.get("name"), part.get("since")) for part in item]


@functools.lru_cache(None)
def since(owner, name, kind):
    if owner not in known:
        return None
    first, parts = known[owner]
    for tag, part, version in parts:
        if tag == kind and part.split(")")[0] == name:
            return max(first, int(float(version))) if version else first
    return min(filter(None, (since(part, name, kind) for tag, part, _ in parts if tag in ("extends", "implements"))), default=None)


files = [str(path) for path in (pathlib.Path(__file__).parent.parent / "core/build/classes/kotlin/main").rglob("*.class")]
if not files:
    sys.exit("core is not built")
code = subprocess.run(["javap", "-c", "-p", *files], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, check=True).stdout
used = set(re.findall(r'// (?:Interface)?(Method|Field) (java[\w/$]*)\."?([<>\w$]+)"?:(\S+)', code))
missing = 0
for kind, owner, name, form in sorted(used):
    if (owner, name) in HIDDEN:
        continue
    version = since(owner, name + form.split(")")[0] if kind == "Method" else name, kind.lower())
    if version is None or version > LOWEST:
        missing += 1
        print(f"{owner}.{name}{form}", f"since API {version}" if version else "unknown")
print(f"{len(used)} looked at, {missing} missing")
sys.exit(missing > 0)
