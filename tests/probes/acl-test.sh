#!/bin/bash
# Does the asset ACL follow the POLICY repo or the SCRAPE repo?
#
# A/B in a single comment posted to $GIU_PROBE_REPO_ALT (the verifying account CAN read):
#   A = uploaded against $GIU_PROBE_REPO_ALT   -> the verifying account should SEE it
#   B = uploaded against $GIU_PROBE_REPO_PRIVATE (personal, the verifying account has NO access)
#       -> the verifying account should NOT see it, even though the comment is readable.
#
# The scrape page for both is $GIU_PROBE_REPO/pull/1, which the verifying account CAN read.
# So if the ACL followed the scrape repo, B would be visible. If it followed the policy
# repo, B is not. That distinguishes the two hypotheses cleanly.
set -uo pipefail
GIU="$(cd "$(dirname "$0")/../.." && pwd)/bin/github-image-uploader"
IMG="$(cd "$(dirname "$0")/.." && pwd)/fixtures/spike-test.png"

echo "=== minting two assets against different policy repos ==="
A=$("$GIU" upload --repo $GIU_PROBE_REPO_ALT "$IMG" --json | jq -r '.assets[]')
echo "  A (policy repo = $GIU_PROBE_REPO_ALT): ${A##*/}"
B=$("$GIU" upload --repo $GIU_PROBE_REPO_PRIVATE "$IMG" --json | jq -r '.assets[]')
echo "  B (policy repo = $GIU_PROBE_REPO_PRIVATE):          ${B##*/}"
[ -z "$A" ] || [ -z "$B" ] && { echo "upload failed"; exit 1; }

echo
echo "=== posting both into $GIU_PROBE_REPO_ALT#1 ==="
CID=$(gh api repos/$GIU_PROBE_REPO_ALT/issues/1/comments -X POST \
  -f body="ACL test.

A (uploaded against $GIU_PROBE_REPO_ALT):
![A]($A)

B (uploaded against $GIU_PROBE_REPO_PRIVATE):
![B]($B)" --jq .id)
echo "  comment id=$CID"

echo
echo "=== fetching as the verifying account ==="
PAT=$(op read "$GIU_OP_PAT_ITEM") \
  || { echo "could not read the verifying account PAT"; exit 1; }

WHO=$(GH_TOKEN="$PAT" gh api user --jq .login 2>&1)
echo "  identity: $WHO"
echo "  can read $GIU_PROBE_REPO_ALT: $(GH_TOKEN="$PAT" gh api repos/$GIU_PROBE_REPO_ALT --jq .full_name 2>&1 | head -1)"
echo "  can read $GIU_PROBE_REPO_PRIVATE: $(GH_TOKEN="$PAT" gh api repos/$GIU_PROBE_REPO_PRIVATE --jq .full_name 2>&1 | head -1)"

HTML=$(GH_TOKEN="$PAT" gh api "repos/$GIU_PROBE_REPO_ALT/issues/comments/$CID" \
  -H "Accept: application/vnd.github.html+json" --jq .body_html)

echo
i=0
while IFS= read -r src; do
  i=$((i+1))
  lbl=$([ $i -eq 1 ] && echo "A ($GIU_PROBE_REPO_ALT)" || echo "B ($GIU_PROBE_REPO_PRIVATE)")
  code=$(curl -sSL -o /dev/null -w '%{http_code}' "$src")
  bytes=$(curl -sSL -o /dev/null -w '%{size_download}' "$src")
  echo "  $lbl -> HTTP $code, $bytes bytes"
done < <(printf '%s' "$HTML" | tr '>' '>\n' \
         | grep -o 'src="[^"]*private-user-images[^"]*"' \
         | sed -e 's/^src="//' -e 's/"$//' -e 's/&amp;/\&/g')

echo
echo "interpretation: if A succeeds and B 403/404s, the ACL follows the POLICY repo."
