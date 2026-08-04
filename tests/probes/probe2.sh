#!/bin/bash
# Settles the empirical questions raised by the adversarial plan review.
# Prints only status codes, counts, and lengths - never credential values.
set -uo pipefail
SCRATCH="$(cd "$(dirname "$0")" && pwd)"
source "$(dirname "$0")/config.sh"
load_session

echo "############ Q1: which pages carry the upload widget? ############"
printf '%-58s %-6s %-5s %-5s %-6s %s\n' PAGE HTTP AUTH WIDG REPOIDS CSRF
for u in \
  "$GIU_PROBE_REPO/pull/1" \
  "$GIU_PROBE_REPO/issues/2" \
  "$GIU_PROBE_REPO/issues/new" \
  "$GIU_PROBE_REPO/compare/main...feature" \
  "$GIU_PROBE_REPO" \
  "$GIU_PROBE_OWNER/giu-test-noissues/issues/new" \
  "$GIU_PROBE_OWNER/giu-test-noissues/compare/main...main" \
  "$GIU_PROBE_OWNER/giu-test-noissues" \
  "$GIU_PROBE_OWNER/giu-test-empty/issues/new" \
  "$GIU_PROBE_OWNER/giu-test-empty" \
  ; do
  URL="https://github.com/$u"
  body="$SCRATCH/p_$(echo "$u" | tr '/.' '__').html"
  code=$(CK "" | curl --config - -sSL -o "$body" -w '%{http_code}' "$URL" 2>/dev/null)
  read -r auth widg ids csrf < <(python3 - "$body" <<'PY'
import re,sys
try: h=open(sys.argv[1],encoding='utf-8',errors='replace').read()
except Exception: print("ERR 0 0 0"); raise SystemExit
auth = "yes" if ('dotcom_user' in h or 'the uploading account' in h) and 'Sign in to GitHub' not in h else "NO"
widg = len(re.findall(r'<file-attachment', h))
ids  = sorted(set(re.findall(r'data-upload-repository-id="([^"]*)"', h)))
m    = re.search(r'<input type="hidden" value="([^"]+)" data-csrf="true" class="[^"]*upload-policy[^"]*"', h)
print(auth, widg, (",".join(ids) or "-"), (len(m.group(1)) if m else 0))
PY
)
  printf '%-58s %-6s %-5s %-5s %-6s %s\n' "$u" "$code" "$auth" "$widg" "$ids" "$csrf"
done

echo
echo "############ Q2: does one CSRF token survive N policy POSTs? ############"
PR="$GIU_PROBE_SCRAPE_PR"
HDRS=$(CK "" | curl --config - -sS -D - -o "$SCRATCH/q2.html" "$PR")
GH1=$(printf '%s\n' "$HDRS" | grep -i '^set-cookie: _gh_sess=' | head -1 | sed -E 's/^[^=]+=([^;]+);.*/\1/')
CSRF=$(python3 -c "
import re,sys
h=open('$SCRATCH/q2.html',encoding='utf-8',errors='replace').read()
m=re.search(r'<input type=\"hidden\" value=\"([^\"]+)\" data-csrf=\"true\" class=\"[^\"]*upload-policy[^\"]*\"',h)
print(m.group(1) if m else '')")
RID=$(gh api repos/$GIU_PROBE_REPO --jq .id)
echo "scraped once: csrf=${#CSRF} chars, _gh_sess=${#GH1} chars, rest-api repo id=$RID"
[ -z "$CSRF" ] && { echo "  no CSRF - aborting Q2"; exit 1; }
for i in 1 2 3; do
  R=$(CK "$GH1" | curl --config - -sS -D "$SCRATCH/h_$i.txt" \
      -H 'Accept: application/json' -H 'X-Requested-With: XMLHttpRequest' \
      -H 'Origin: https://github.com' -H "Referer: $PR" \
      -F "authenticity_token=$CSRF" -F "content_type=image/png" -F "name=n$i.png" \
      -F "size=666" -F "repository_id=$RID" \
      -w '\n__H__%{http_code}' "https://github.com/upload/policies/assets")
  C=${R##*__H__}
  ROT=$(grep -ci '^set-cookie: _gh_sess=' "$SCRATCH/h_$i.txt" || true)
  echo "  policy POST #$i -> HTTP $C  (_gh_sess rotated this response: $ROT)"
done

echo
echo "############ Q3: does a scraped id ever disagree with the REST id? ############"
for r in giu-test-normal giu-test-alt; do
  rid=$(gh api "repos/$GIU_PROBE_OWNER/$r" --jq .id)
  echo "  $GIU_PROBE_OWNER/$r  rest=$rid"
done
