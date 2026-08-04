#!/bin/bash
# Cross-user visibility check for GitHub attachment images.
# Run as a DIFFERENT GitHub user who has read access to the repo.
#   usage: ./verify-as-teammate.sh <owner/repo> <pr-number>
# Proves: this account can render the PR body AND fetch the image bytes.
set -uo pipefail
REPO="${1:?owner/repo required}"
PR="${2:?pr number required}"

echo "running as: $(gh api user --jq .login)"
echo "target:     $REPO#$PR"

html=$(gh api "repos/$REPO/pulls/$PR" -H "Accept: application/vnd.github.html+json" --jq .body_html 2>&1) || {
  echo "FAIL: cannot read the PR at all (no repo access?)"; exit 1; }

src=$(printf '%s' "$html" | tr '>' '>\n' \
  | grep -o 'src="[^"]*private-user-images[^"]*"' | head -1 \
  | sed -e 's/^src="//' -e 's/"$//' -e 's/&amp;/\&/g')

if [ -z "$src" ]; then
  echo "FAIL: no signed image URL in the rendered body"
  printf '%s\n' "$html" | head -c 300; exit 1
fi
echo "signed URL minted: yes ($(printf '%s' "$src" | wc -c | tr -d ' ') chars)"

read -r code bytes ctype < <(curl -sSL -o /dev/null \
  -w '%{http_code} %{size_download} %{content_type}\n' "$src")
echo "image fetch:  status=$code bytes=$bytes type=$ctype"

if [ "$code" = "200" ] && [ "$bytes" -gt 0 ] && [ "${ctype#image/}" != "$ctype" ]; then
  echo "PASS - this account can see the attachment"
else
  echo "FAIL - image not retrievable by this account"; exit 1
fi
