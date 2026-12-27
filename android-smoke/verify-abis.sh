#!/usr/bin/env bash
#
# Statically verifies the Android native libraries produced by the buildNative
# task: ABI/machine type, 16 KB page alignment, JNI entry points and shared
# library dependencies.
#
# Usage: verify-abis.sh [abi ...]   (default: all four ABIs)
set -euo pipefail

export LC_ALL=C

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ABIS=("$@")
if [ ${#ABIS[@]} -eq 0 ]; then
    ABIS=(arm64-v8a armeabi-v7a x86 x86_64)
fi

fail() {
    echo "error: $*" >&2
    exit 1
}

for tool in readelf nm; do
    command -v "$tool" >/dev/null 2>&1 || fail "required tool not found: $tool (install binutils)"
done

expected_machine() {
    case "$1" in
        arm64-v8a)   echo "AArch64" ;;
        armeabi-v7a) echo "ARM" ;;
        x86)         echo "Intel 80386" ;;
        x86_64)      echo "X86-64" ;;
        *)           fail "unknown ABI: $1" ;;
    esac
}

for abi in "${ABIS[@]}"; do
    dir="$ROOT/tree-sitter/src/main/jniLibs/$abi"
    [ -d "$dir" ] || fail "missing Android libraries for $abi: $dir (run ./gradlew :tree-sitter:buildNative -PandroidAbis=$(IFS=,; echo "${ABIS[*]}"))"

    shopt -s nullglob
    libs=("$dir"/*.so)
    shopt -u nullglob
    [ ${#libs[@]} -gt 0 ] || fail "no .so files in $dir"

    for lib in "${libs[@]}"; do
        machine=$(readelf -hW "$lib" | awk -F: '/Machine:/{sub(/^[ \t]+/, "", $2); print $2}')
        expected=$(expected_machine "$abi")
        case "$machine" in
            *"$expected"*) ;;
            *) fail "$lib: ELF machine '$machine' does not match $abi (expected $expected)" ;;
        esac

        aligns=$(readelf -lW "$lib" | awk '$1 == "LOAD" { print $NF }' | sort -u)
        if [ "$aligns" != "0x4000" ]; then
            fail "$lib: LOAD alignment is [$aligns], expected 0x4000 (16 KB)"
        fi

        if [ "$(nm -D "$lib" | grep -c ' T Java_')" -eq 0 ]; then
            fail "$lib: no Java_* JNI entry points found"
        fi

        if [ "$(basename "$lib")" = "libtree-sitter.so" ]; then
            if [ "$(nm -D "$lib" | grep -c ' T JNI_OnLoad')" -eq 0 ]; then
                fail "$lib: JNI_OnLoad is missing"
            fi
        fi

        unexpected=$(readelf -dW "$lib" \
            | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' \
            | grep -v -E '^(libc|libm|libdl|liblog)\.so$' || true)
        if [ -n "$unexpected" ]; then
            fail "$lib: unexpected shared library dependencies: $unexpected"
        fi

        echo "ok: $abi $(basename "$lib")"
    done
done

echo "all Android native libraries passed"
