#!/bin/bash
# Full attachment upload: page GET (CSRF) -> policy POST -> S3 PUT -> finalize.
# All credentials stay in shell variables. Only non-secret diagnostics are printed.
set -uo pipefail
SCRATCH="$(cd "$(dirname "$0")" && pwd)"
REPO_ID=1322218690
PR_URL="$GIU_PROBE_SCRAPE_PR"
FILE="$SCRATCH/spike-test.png"
NAME="spike-test.png"
CT="image/png"
SIZE=$(wc -c < "$FILE" | tr -d ' ')

source "$(dirname "$0")/config.sh"
load_session

# ---- 1. GET the PR page: fresh _gh_sess + the CSRF token bound to it ----
HDRS=$(COOKIE_LINE "" | curl --config - -sS -D - -o "$SCRATCH/pr2.html" "$PR_URL")
GH_SESS=$(printf '%s\n' "$HDRS" | grep -i '^set-cookie: _gh_sess=' | head -1 | sed -E 's/^[^=]+=([^;]+);.*/\1/')
CSRF=$(python3 - "$SCRATCH/pr2.html" <<'PY'
import re,sys
h=open(sys.argv[1],encoding='utf-8',errors='replace').read()
m=re.search(r'<input type="hidden" value="([^"]+)" data-csrf="true" class="[^"]*upload-policy[^"]*"',h)
print(m.group(1) if m else '')
PY
)
echo "=== step 1: page fetch ==="
echo "  _gh_sess: ${#GH_SESS} chars | upload CSRF: ${#CSRF} chars"
[ -z "$CSRF" ] && { echo "  FAILED to extract CSRF token"; exit 1; }

# ---- 2. POST the upload policy ----
POLICY=$(COOKIE_LINE "$GH_SESS" | curl --config - -sS \
  -H 'Accept: application/json' -H 'X-Requested-With: XMLHttpRequest' \
  -H 'Origin: https://github.com' -H "Referer: $PR_URL" \
  -F "authenticity_token=$CSRF" -F "content_type=$CT" -F "name=$NAME" \
  -F "size=$SIZE" -F "repository_id=$REPO_ID" \
  -w '\n__HTTP__%{http_code}' \
  "https://github.com/upload/policies/assets")
CODE=${POLICY##*__HTTP__}; POLICY=${POLICY%$'\n'__HTTP__*}
echo "=== step 2: policy POST -> HTTP $CODE ==="
if [ "$CODE" != "201" ] && [ "$CODE" != "200" ]; then
  echo "  body (first 400 chars): ${POLICY:0:400}"; exit 1
fi
echo "  response keys: $(jq -r 'keys_unsorted|join(", ")' <<<"$POLICY")"
UPLOAD_URL=$(jq -r '.upload_url' <<<"$POLICY")
ASSET_UPLOAD_URL=$(jq -r '.asset_upload_url' <<<"$POLICY")
ASSET_TOKEN=$(jq -r '.asset_upload_authenticity_token' <<<"$POLICY")
ASSET_HREF=$(jq -r '.asset.href // empty' <<<"$POLICY")
echo "  upload host: $(sed -E 's#(https?://[^/]+).*#\1#' <<<"$UPLOAD_URL")"
echo "  asset.href (pre-finalize): ${ASSET_HREF:-<none>}"

# ---- 3. POST the bytes to the storage backend ----
args=()
while IFS= read -r k; do
  args+=(-F "$k=$(jq -r --arg k "$k" '.form[$k]' <<<"$POLICY")")
done < <(jq -r '.form | keys_unsorted[]' <<<"$POLICY")
args+=(-F "file=@$FILE;type=$CT")
S3CODE=$(curl -sS -o /dev/null -w '%{http_code}' "${args[@]}" "$UPLOAD_URL")
echo "=== step 3: storage upload -> HTTP $S3CODE ==="

# ---- 4. Finalize with GitHub ----
[ "${ASSET_UPLOAD_URL:0:1}" = "/" ] && FIN="https://github.com$ASSET_UPLOAD_URL" || FIN="$ASSET_UPLOAD_URL"
FINAL=$(COOKIE_LINE "$GH_SESS" | curl --config - -sS -X PUT \
  -H 'Accept: application/json' -H "Referer: $PR_URL" -H 'Origin: https://github.com' \
  -F "authenticity_token=$ASSET_TOKEN" -w '\n__HTTP__%{http_code}' "$FIN")
FCODE=${FINAL##*__HTTP__}; FINAL=${FINAL%$'\n'__HTTP__*}
echo "=== step 4: finalize -> HTTP $FCODE ==="
echo "  body: ${FINAL:0:500}"
jq -r '"\nRESULT href: \(.href)"' <<<"$FINAL" 2>/dev/null || true
