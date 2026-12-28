#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
EXTRA_ARGS=(${=SWIFT_BUILD_FLAGS:-})
if [[ -n "${RELEASE_TAG:-}" ]]; then
    python3 scripts/release.py validate "$RELEASE_TAG"
    EXTRA_ARGS+=(--arch arm64 --arch x86_64)
fi

swift build -c "$CONFIG" "${EXTRA_ARGS[@]}" -Xlinker -rpath -Xlinker @executable_path/../Frameworks
BIN_DIR="$(swift build -c "$CONFIG" "${EXTRA_ARGS[@]}" --show-bin-path)"
APP_DIR="$PWD/build/DevStretch.app"
CONTENTS="$APP_DIR/Contents"
SPARKLE=.build/artifacts/sparkle/Sparkle
FRAMEWORK="$SPARKLE/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"

test -x "$BIN_DIR/DevStretch"
test -d "$FRAMEWORK"
rm -rf "$APP_DIR"
mkdir -p "$CONTENTS"/{MacOS,Resources,Frameworks}
cp "$BIN_DIR/DevStretch" "$CONTENTS/MacOS/"
cp DevStretch/Resources/{routine.json,DevStretch.icns} "$CONTENTS/Resources/"
if [[ -d "$BIN_DIR/DevStretch.appintents/Metadata.appintents" ]]; then
    ditto "$BIN_DIR/DevStretch.appintents/Metadata.appintents" "$CONTENTS/Resources/Metadata.appintents"
fi
cp "$SPARKLE/LICENSE" "$CONTENTS/Resources/Sparkle-LICENSE.txt"
ditto "$FRAMEWORK" "$CONTENTS/Frameworks/Sparkle.framework"
python3 scripts/release.py plist "$CONTENTS/Info.plist"

# Preserve the vendor's nested signatures. Only the enclosing app is ad-hoc signed.
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
otool -l "$CONTENTS/MacOS/DevStretch" | grep -F 'path @executable_path/../Frameworks '
if [[ -n "${RELEASE_TAG:-}" ]]; then
    for binary in "$CONTENTS/MacOS/DevStretch" "$CONTENTS/Frameworks/Sparkle.framework/Sparkle"; do
        archs=" $(lipo -archs "$binary") "
        [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || exit 1
    done
fi
echo "Built and signed: $APP_DIR"
