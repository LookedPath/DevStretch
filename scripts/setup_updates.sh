#!/bin/bash
# One-time bootstrap. Run interactively from the maintainer's Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
origin=$(git remote get-url origin)
case "$origin" in
    https://github.com/*) repo=${origin#https://github.com/} ;;
    git@github.com:*) repo=${origin#git@github.com:} ;;
    *) echo "Use a GitHub origin over HTTPS or SSH." >&2; exit 1 ;;
esac
repo=${repo%.git}
[[ "$repo" =~ ^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$ ]] || exit 1
gh api "repos/$repo" --jq 'select(.visibility == "public" and .permissions.admin == true) | .full_name' | grep -Fix "$repo"
if [[ "$(gh api "repos/$repo/pages" --jq .build_type)" != workflow ]]; then
    echo "Select GitHub Actions under repository Settings > Pages first." >&2
    exit 1
fi
secrets=$(gh secret list --repo "$repo" --json name --jq '.[].name')
variables=$(gh variable list --repo "$repo" --json name --jq '.[].name')
if grep -Eq '^SPARKLE_(PRIVATE|PUBLIC)_KEY$' <<< "$secrets"$'\n'"$variables"; then
    echo "Existing Sparkle configuration detected. Refusing to replace keys." >&2
    exit 1
fi
if [[ -n "$(gh release list --repo "$repo" --exclude-drafts --limit 1 --json tagName --jq '.[].tagName')" ]]; then
    echo "An existing release was found. Recover its signing keys instead." >&2
    exit 1
fi
swift package resolve --force-resolved-versions
tool=.build/artifacts/sparkle/Sparkle/bin/generate_keys
account="DevStretch-$repo"
echo "Store the public key as a variable and the private key as an Actions secret on $repo."
read -r -p "Type the exact owner/repository to continue: " confirmation
[[ "$confirmation" == "$repo" ]] || exit 1
"$tool" --account "$account"
public=$("$tool" --account "$account" -p)
tmp=$(mktemp -d)
trap 'rm -f "$tmp/key"; rmdir "$tmp"' EXIT
"$tool" --account "$account" -x "$tmp/key"
test -s "$tmp/key"
gh secret set SPARKLE_PRIVATE_KEY --repo "$repo" < "$tmp/key"
gh variable set SPARKLE_PUBLIC_KEY --repo "$repo" --body "$public"
echo "Configured $repo. Back up the signing key from Keychain account $account securely."
