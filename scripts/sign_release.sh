#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SPARKLE_PRIVATE_KEY:?Set the Sparkle signing secret}"
# Only send the secret to Sparkle tools via stdin.
key=$SPARKLE_PRIVATE_KEY
unset SPARKLE_PRIVATE_KEY
python3 scripts/release.py validate "$RELEASE_TAG"
tools=.build/artifacts/sparkle/Sparkle/bin
out=$(mktemp -d build/signing.XXXXXXXX)
name="DevStretch-$RELEASE_TAG"
archive="$out/$name.zip"
feed="$out/appcast.xml"
ditto -c -k --sequesterRsrc --keepParent build/DevStretch.app "$archive"
if [[ -f "releases/$RELEASE_TAG.txt" ]]; then
    cp "releases/$RELEASE_TAG.txt" "$out/$name.txt"
else
    printf 'DevStretch %s\nSee the GitHub release for details.\n' "$RELEASE_TAG" > "$out/$name.txt"
fi
printf '%s\n' "$key" | "$tools/generate_appcast" --ed-key-file - --embed-release-notes \
    --download-url-prefix "https://github.com/$GITHUB_REPOSITORY/releases/download/$RELEASE_TAG/" "$out"
signature=$(python3 scripts/release.py verify "$feed")
printf '%s\n' "$key" | "$tools/sign_update" --ed-key-file - --verify "$archive" "$signature"
printf '%s\n' "$key" | "$tools/sign_update" --ed-key-file - --verify "$feed"
unset key
mkdir -p build/pages
cp "$feed" build/pages/appcast.xml
cp "$archive" build/
(cd build && shasum -a 256 "$name.zip" > "$name.zip.sha256")
