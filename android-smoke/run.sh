#!/usr/bin/env bash
#
# Builds a minimal APK (aapt2 + d8 + apksigner, no Android Gradle Plugin),
# installs it on the connected device and asserts on the logcat output of
# org.treesitter.smoke.MainActivity.
#
# The native libraries are taken from the jniLibs directories produced by the
# buildNative Gradle task, so this also validates the ABI mapping and the
# lib<name>.so file names.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SDK=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
if [ -z "$SDK" ]; then
    echo "error: set ANDROID_HOME or ANDROID_SDK_ROOT" >&2
    exit 1
fi

ADB=${ADB:-adb}
BUILD_TOOLS=${BUILD_TOOLS:-$(ls -d "$SDK"/build-tools/*/ 2>/dev/null | sort -V | tail -1)}
BUILD_TOOLS=${BUILD_TOOLS%/}
ANDROID_JAR=${ANDROID_JAR:-$(ls "$SDK"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -1)}

if [ -z "$BUILD_TOOLS" ] || [ ! -x "$BUILD_TOOLS/aapt2" ]; then
    echo "error: Android build-tools not found under $SDK/build-tools" >&2
    exit 1
fi
if [ -z "$ANDROID_JAR" ] || [ ! -f "$ANDROID_JAR" ]; then
    echo "error: android.jar not found under $SDK/platforms" >&2
    exit 1
fi

if ! "$ADB" get-state >/dev/null 2>&1; then
    echo "error: no Android device or emulator connected" >&2
    exit 1
fi

ABI=$("$ADB" shell getprop ro.product.cpu.abilist 2>/dev/null | tr -d '\r' | cut -d, -f1)
if [ -z "$ABI" ]; then
    ABI=$("$ADB" shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')
fi

case "$ABI" in
    arm64-v8a)   TARGET=aarch64-linux-android ;;
    armeabi-v7a) TARGET=armv7a-linux-androideabi ;;
    x86)         TARGET=i686-linux-android ;;
    x86_64)      TARGET=x86_64-linux-android ;;
    *)
        echo "error: unsupported device ABI: '$ABI'" >&2
        exit 1
        ;;
esac

CORE_LIB="$ROOT/tree-sitter/src/main/jniLibs/$ABI/libtree-sitter.so"
JSON_LIB="$ROOT/tree-sitter-json/src/main/jniLibs/$ABI/libtree-sitter-json.so"
for lib in "$CORE_LIB" "$JSON_LIB"; do
    if [ ! -f "$lib" ]; then
        echo "error: missing $lib" >&2
        echo "run: ./gradlew :tree-sitter:buildNative :tree-sitter-json:buildNative -PandroidAbis=$ABI" >&2
        exit 1
    fi
done

WORK="$ROOT/build/android-smoke"
rm -rf "$WORK"
mkdir -p "$WORK/classes" "$WORK/dex" "$WORK/apk/lib/$ABI"

echo "building smoke APK for $ABI ($TARGET)"

SOURCES=()
while IFS= read -r source; do
    SOURCES+=("$source")
done < <(find "$ROOT/tree-sitter/src/main/java" "$ROOT/tree-sitter-json/src/main/java" "$ROOT/android-smoke/src" -name '*.java')
javac --release 11 -encoding UTF-8 -cp "$ANDROID_JAR" -d "$WORK/classes" "${SOURCES[@]}"

CLASSES=()
while IFS= read -r class_file; do
    CLASSES+=("$class_file")
done < <(find "$WORK/classes" -name '*.class')
"$BUILD_TOOLS/d8" --min-api 23 --lib "$ANDROID_JAR" --output "$WORK/dex" "${CLASSES[@]}"

"$BUILD_TOOLS/aapt2" link \
    -o "$WORK/base.apk" \
    -I "$ANDROID_JAR" \
    --manifest "$ROOT/android-smoke/AndroidManifest.xml" \
    --min-sdk-version 33 \
    --target-sdk-version 36 \
    --version-code 1 \
    --version-name 1.0

cp "$WORK/dex/classes.dex" "$WORK/apk/classes.dex"
cp "$CORE_LIB" "$WORK/apk/lib/$ABI/libtree-sitter.so"
cp "$JSON_LIB" "$WORK/apk/lib/$ABI/libtree-sitter-json.so"
python3 - "$WORK/base.apk" "$WORK/apk" <<'PY'
import os
import sys
import zipfile

apk, root = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk, "a", zipfile.ZIP_DEFLATED) as archive:
    for dirpath, _, filenames in os.walk(root):
        for filename in filenames:
            full_path = os.path.join(dirpath, filename)
            arcname = os.path.relpath(full_path, root).replace(os.sep, "/")
            archive.write(full_path, arcname)
PY

"$BUILD_TOOLS/zipalign" -f 4 "$WORK/base.apk" "$WORK/aligned.apk"

KEYSTORE="$ROOT/build/android-smoke-debug.keystore"
if [ ! -f "$KEYSTORE" ]; then
    keytool -genkeypair -keystore "$KEYSTORE" -storepass android -keypass android \
        -alias androiddebugkey -dname "CN=Android Debug,O=Android,C=US" \
        -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1
fi
"$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-pass pass:android --key-pass pass:android \
    --out "$WORK/app.apk" "$WORK/aligned.apk"

if ! INSTALL_OUTPUT=$("$ADB" install -r -t "$WORK/app.apk" 2>&1); then
    printf '%s\n' "$INSTALL_OUTPUT" >&2
    echo "hint: unlock the device and allow USB installation when prompted" >&2
    echo "      (vivo: Developer options > USB installation / 通过 USB 安装应用)" >&2
    exit 1
fi
"$ADB" shell am force-stop org.treesitter.smoke
"$ADB" logcat -c
"$ADB" shell am start -W -n org.treesitter.smoke/.MainActivity >/dev/null

for _ in $(seq 1 60); do
    LOG=$("$ADB" logcat -d -s "TSSmoke:*" 2>/dev/null || true)
    if printf '%s\n' "$LOG" | grep -q "TSSmoke OK"; then
        printf '%s\n' "$LOG" | grep "TSSmoke"
        echo "smoke test passed (ABI $ABI)"
        exit 0
    fi
    if printf '%s\n' "$LOG" | grep -q "TSSmoke FAIL"; then
        printf '%s\n' "$LOG" >&2
        echo "smoke test failed (ABI $ABI)" >&2
        exit 1
    fi
    sleep 0.5
done

"$ADB" logcat -d -s "TSSmoke:*" >&2 || true
echo "smoke test timed out (ABI $ABI)" >&2
exit 1
