#!/bin/bash
# Builds Vendor/SvtAv1Enc.xcframework — the AV1 encoder Sami links.
#
# Why this exists: VideoToolbox has no AV1 encoder on any Apple device (it
# decodes AV1 on M3/A17 Pro and later, and encodes nothing), so AV1 output
# needs a software encoder inside the app. SVT-AV1 is BSD-3-Clause-Clear plus
# the AOMedia Patent License 1.0 — both permissive, which is the floor for a
# paid App Store app. The previous implementation ran a Homebrew
# `SvtAv1EncApp` through /usr/bin/env, which exists on no customer's Mac and
# which the sandbox would not let the app execute if it did.
#
# The output is committed, so a normal build (and Xcode Cloud) never runs this.
# Run it only to move to a new SVT-AV1 release:
#
#     scripts/build-svtav1.sh            # the pinned tag
#     SVT_TAG=v4.3.0 scripts/build-svtav1.sh
#
# Needs cmake and ninja (brew install cmake ninja). No nasm: every slice is
# arm64, whose NEON kernels are C intrinsics rather than assembly files.
#
# SVE and SVE2 are off because no Apple chip implements either; the NEON,
# dot-product and I8MM kernels stay, and are chosen at run time.
#
# Each slice gets its own CMAKE_OUTPUT_DIRECTORY. Upstream's default is
# `Bin/<config>` inside the *source* tree, shared by every build directory,
# so three slices silently overwrite one library and the xcframework step
# then fails on paths that look right.
set -euo pipefail

SVT_TAG="${SVT_TAG:-v4.2.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Vendor/SvtAv1Enc.xcframework"
WORK="${TMPDIR:-/tmp}/sami-svtav1-$SVT_TAG"
MIN_OS=26.0

mkdir -p "$WORK"
if [ ! -d "$WORK/src/.git" ]; then
    git clone --depth 1 --branch "$SVT_TAG" \
        https://gitlab.com/AOMediaCodec/SVT-AV1.git "$WORK/src"
fi

# One static library per platform. Only the encoder library is built — no
# decoder, no apps, no tests — and LTO is off because a static archive of LTO
# bitcode ties the app to this exact toolchain.
build_slice() {
    local name="$1" sysroot="$2" archs="$3" target_flag="$4"
    local dir="$WORK/build-$name"
    cmake -S "$WORK/src" -B "$dir" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_SYSTEM_NAME="$( [ "$sysroot" = macosx ] && echo Darwin || echo iOS )" \
        -DCMAKE_OSX_SYSROOT="$sysroot" \
        -DCMAKE_OSX_ARCHITECTURES="$archs" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_OS" \
        -DCMAKE_C_FLAGS="$target_flag" \
        -DCMAKE_CXX_FLAGS="$target_flag" \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_APPS=OFF \
        -DBUILD_TESTING=OFF \
        -DSVT_AV1_LTO=OFF \
        -DENABLE_SVE=OFF \
        -DENABLE_SVE2=OFF \
        -DLOG_QUIET=ON \
        -DCMAKE_OUTPUT_DIRECTORY="$dir/out" \
        -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF \
        >/dev/null
    ninja -C "$dir" SvtAv1Enc >/dev/null
    test -f "$dir/out/libSvtAv1Enc.a"
    echo "$dir/out/libSvtAv1Enc.a"
}

MAC_LIB="$(build_slice macos macosx arm64 "-mmacosx-version-min=$MIN_OS")"
IOS_LIB="$(build_slice ios iphoneos arm64 "-miphoneos-version-min=$MIN_OS")"
SIM_LIB="$(build_slice sim iphonesimulator arm64 "-mios-simulator-version-min=$MIN_OS")"

# The public headers, plus a module map so Swift can `import SvtAv1Enc`.
HEADERS="$WORK/headers"
rm -rf "$HEADERS"
mkdir -p "$HEADERS"
cp "$WORK"/src/Source/API/*.h "$HEADERS/"
cat > "$HEADERS/module.modulemap" <<'EOF'
module SvtAv1Enc {
    header "EbSvtAv1Enc.h"
    link "SvtAv1Enc"
    export *
}
EOF

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
for lib in "$MAC_LIB" "$IOS_LIB" "$SIM_LIB"; do
    strip -S -x "$lib" 2>/dev/null || true
done
xcodebuild -create-xcframework \
    -library "$MAC_LIB" -headers "$HEADERS" \
    -library "$IOS_LIB" -headers "$HEADERS" \
    -library "$SIM_LIB" -headers "$HEADERS" \
    -output "$OUT" >/dev/null

cp "$WORK/src/LICENSE.md" "$OUT/LICENSE.md"
cp "$WORK/src/PATENTS.md" "$OUT/PATENTS.md"
echo "$SVT_TAG" > "$OUT/VERSION"
du -sh "$OUT"
