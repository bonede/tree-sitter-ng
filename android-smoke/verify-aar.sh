#!/usr/bin/env bash
#
# Verifies that the Android AAR contains the manifest, consumer ProGuard rules,
# a native library for every expected ABI, and no bundled classes (they come
# from the tree-sitter JAR the AAR depends on).
#
# Usage: verify-aar.sh [aar] [abi ...]
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
AAR=${1:-$(ls "$ROOT"/tree-sitter/build/android-aar/*.aar 2>/dev/null | head -1)}
if [ -z "$AAR" ] || [ ! -f "$AAR" ]; then
    echo "error: AAR not found (run ./gradlew :tree-sitter:androidAar)" >&2
    exit 1
fi
shift || true

ABIS=("$@")
if [ ${#ABIS[@]} -eq 0 ]; then
    ABIS=(arm64-v8a armeabi-v7a x86 x86_64)
fi

python3 - "$AAR" "${ABIS[@]}" <<'PY'
import io
import sys
import zipfile

aar, abis = sys.argv[1], sys.argv[2:]
required = ["AndroidManifest.xml", "classes.jar", "proguard.txt"]
required += ["jni/%s/libtree-sitter.so" % abi for abi in abis]
with zipfile.ZipFile(aar) as archive:
    names = set(archive.namelist())
    missing = [name for name in required if name not in names]
    if missing:
        sys.exit("missing AAR entries: %s" % ", ".join(missing))
    with zipfile.ZipFile(io.BytesIO(archive.read("classes.jar"))) as classes:
        bundled = [name for name in classes.namelist() if name.endswith(".class")]
if bundled:
    sys.exit("classes.jar must be empty, found e.g. %s" % bundled[0])
print("AAR ok: " + ", ".join(required))
PY
