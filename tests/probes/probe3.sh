#!/bin/bash
# Is the upload-policy CSRF token session-bound (usable for ANY repo) or repo-bound?
# Scrapes ONE page in repo A, then requests policies for repos B and C.
set -uo pipefail
SCRATCH="$(cd "$(dirname "$0")" && pwd)"
FILE="$SCRATCH/../fixtures/spike-test.png"
SIZE=$(wc -c < "$FILE" | tr -d ' ')

source "$(dirname "$0")/config.sh"
load_session

SCRAPE="$GIU_PROBE_SCRAPE_PR"
echo "scrape source: $SCRAPE"
HDRS=$(CK "" | curl --config - -sS -D - -o "$SCRATCH/q3.html" "$SCRAPE")
GH=$(printf '%s\n' "$HDRS" | grep -i '^set-cookie: _gh_sess=' | head -1 | sed -E 's/^[^=]+=([^;]+);.*/\1/')
CSRF=$(python3 -c "
import re
h=open('$SCRATCH/q3.html',encoding='utf-8',errors='replace').read()
m=re.search(r'<input type=\"hidden\" value=\"([^\"]+)\" data-csrf=\"true\" class=\"[^\"]*upload-policy[^\"]*\"',h)
print(m.group(1) if m else '')")
echo "  csrf=${#CSRF} gh_sess=${#GH}"
[ -z "$CSRF" ] && { echo "no csrf"; exit 1; }

policy() { # $1=repo_id $2=label
  CK "$GH" | curl --config - -sS \
    -H 'Accept: application/json' -H 'X-Requested-With: XMLHttpRequest' \
    -H 'Origin: https://github.com' -H "Referer: $SCRAPE" \
    -F "authenticity_token=$CSRF" -F "content_type=image/png" -F "name=x.png" \
    -F "size=$SIZE" -F "repository_id=$1" \
    -w '\n__H__%{http_code}' "https://github.com/upload/policies/assets"
}

echo
echo "=== cross-repo policy requests using repo-A's token ==="
for pair in "$GIU_PROBE_REPO_NAME:same-repo (control)" "$GIU_PROBE_REPO_EMPTY:DIFFERENT repo, zero commits" "$GIU_PROBE_REPO_ALT_NAME:DIFFERENT repo"; do
  r="${pair%%:*}"; lbl="${pair#*:}"
  rid=$(gh api "repos/$GIU_PROBE_OWNER/$r" --jq .id)
  R=$(policy "$rid"); C=${R##*__H__}; B=${R%$'\n'__H__*}
  printf '  %-22s id=%-12s -> HTTP %s' "$r" "$rid" "$C"
  if [ "$C" = "201" ] || [ "$C" = "200" ]; then
    echo "   ($lbl)"
    eval "P_$(echo "$r" | tr '-' '_')=\$B"
  else
    echo "   FAILED ($lbl): ${B:0:160}"
  fi
done

echo
echo "=== full upload+finalize into giu-test-alt using giu-test-normal's token ==="
P="${P_attachment_spike:-}"
if [ -z "$P" ]; then echo "  no policy - skipping"; exit 1; fi
UP=$(jq -r '.upload_url' <<<"$P"); AU=$(jq -r '.asset_upload_url' <<<"$P")
AT=$(jq -r '.asset_upload_authenticity_token' <<<"$P")
args=(); while IFS= read -r k; do args+=(-F "$k=$(jq -r --arg k "$k" '.form[$k]' <<<"$P")"); done < <(jq -r '.form|keys_unsorted[]' <<<"$P")
args+=(-F "file=@$FILE;type=image/png")
echo "  storage upload -> HTTP $(curl -sS -o /dev/null -w '%{http_code}' "${args[@]}" "$UP")"
FIN=$(CK "$GH" | curl --config - -sS -X PUT -H 'Accept: application/json' \
  -H "Referer: $SCRAPE" -H 'Origin: https://github.com' \
  -F "authenticity_token=$AT" -w '\n__H__%{http_code}' "https://github.com$AU")
echo "  finalize -> HTTP ${FIN##*__H__}"
jq -r '"  HREF: \(.href)"' <<<"${FIN%$'\n'__H__*}" 2>/dev/null || true
