#!/bin/bash
# inside.sh <out.apk> <keystore> [package] [full|player-only]: the Android app, built in the
# container: /src the repository, read only, /work the scratch space kept
# between builds.
set -euo pipefail
out="$1" keystore="$2" package="${3:-io.github.pocketnative}" variant="${4:-full}"
cd /src
if [ "$variant" = player-only ]; then
    echo "== building player-only app without LLVM or the on-phone game builder"
    cargo build --release --locked --no-default-features --target aarch64-linux-android -p pocket-native-android
else
    [ "$variant" = full ] || { echo "unknown Android build variant: $variant"; exit 2; }
    llvm=$(sed -n 's/.*String LLVM = "\(.*\)";/\1/p' scripts/android/java/io/github/pocketnative/Builder.java)
    compiler_dir=/work/llvm-build
    compiler="$compiler_dir/llvm-$llvm-android.zip"
    echo "== building Android compiler from source, LLVM $llvm"
    JOBS=2 ANDROID_NDK="$ANDROID_NDK_HOME" bash kit/build-llvm.sh "$compiler_dir" android
    [ -s "$compiler" ] || { echo "the LLVM build did not produce $compiler"; exit 1; }
    cargo build --release --locked --target aarch64-linux-android -p pocket-native-android
fi
"$NDK_BIN/llvm-strip" -o /work/libpocketnative.so "$CARGO_TARGET_DIR/aarch64-linux-android/release/libpocketnative.so"
# the titles: profiles, and the overrides and shader lists a game built
# on the phone takes
rm -rf /work/assets && mkdir -p /work/assets
cp -r titles /work/assets/
# the licenses, as the kit puts them beside the program
python3 tools/third_party.py /work/assets/THIRD_PARTY_LICENSES.txt pocket-native-android aarch64-linux-android >/dev/null
cp LICENSE CREDITS.md assets/fonts/OFL.txt /work/assets/
# the compiler a game is built with on the phone
if [ "$variant" = full ]; then cp "$compiler" /work/assets/; fi
label="Pocket Native"
[ "$package" = io.github.pocketnative ] || label="Pocket Native (test)"
bash scripts/android/make_apk.sh "$package" "$label" /work/libpocketnative.so /work/assets "$out" "$keystore" "$variant"
