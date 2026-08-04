#!/bin/bash
# Step 1: authenticate to the PR page, capture _gh_sess, locate the upload policy token.
# Secrets stay in shell variables; nothing sensitive is printed or written to disk.
set -uo pipefail
SCRATCH="$(cd "$(dirname "$0")" && pwd)"
URL="$GIU_PROBE_SCRAPE_PR"

source "$(dirname "$0")/config.sh"
load_session

HDRS=$(printf 'header = "Cookie: user_session=%s; __Host-user_session_same_site=%s; logged_in=yes"\nuser-agent = "%s"\n' "$US" "$US" "$UA" \
  | curl --config - -sS -D - -o "$SCRATCH/pr.html" "$URL")

echo "=== status ==="
printf '%s\n' "$HDRS" | grep -E '^HTTP/'

echo "=== set-cookie names returned ==="
printf '%s\n' "$HDRS" | grep -i '^set-cookie:' | sed -E 's/^[Ss]et-[Cc]ookie: ([^=]+)=.*/  \1/'

# Extract _gh_sess into memory only
GH_SESS=$(printf '%s\n' "$HDRS" | grep -i '^set-cookie: _gh_sess=' | head -1 | sed -E 's/^[^=]+=([^;]+);.*/\1/')
echo "=== _gh_sess captured: ${#GH_SESS} chars ==="

echo "=== authenticated? ==="
if grep -q 'the uploading account' "$SCRATCH/pr.html"; then echo "  yes - own login present in page"; else echo "  NO - page looks anonymous"; fi
grep -c 'Sign in to GitHub' "$SCRATCH/pr.html" | sed 's/^/  signin-form matches: /'
echo "  page bytes: $(wc -c < "$SCRATCH/pr.html")"

echo "=== upload-related attributes present ==="
grep -o 'data-upload-policy-url="[^"]*"' "$SCRATCH/pr.html" | sort -u | head -5
grep -o 'upload/policies/[a-z]*' "$SCRATCH/pr.html" | sort -u | head -5
grep -o 'data-upload-policy-authenticity-token="[^"]\{0,12\}' "$SCRATCH/pr.html" | sed -E 's/(token=").{0,12}/\1<redacted>/' | sort -u | head -3
grep -c 'data-upload-policy-authenticity-token' "$SCRATCH/pr.html" | sed 's/^/  policy-token occurrences: /'
grep -o 'data-upload-repository-id="[^"]*"' "$SCRATCH/pr.html" | sort -u | head -3
grep -c 'file-attachment' "$SCRATCH/pr.html" | sed 's/^/  file-attachment elements: /'
