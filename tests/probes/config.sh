#!/bin/bash
# Shared configuration for the probe scripts.
#
# These probes talk to real GitHub with a real session cookie, so nothing is
# hardcoded. Set these in your environment before running any probe:
#
#   GIU_PROBE_SCRAPE_PR     a pull request URL your session can read. The CSRF token is
#                           session-bound, so any PR page works.
#   GIU_PROBE_OWNER         owner under which the test repos live
#   GIU_PROBE_REPO          owner/repo to upload against (probe2, probe3)
#   GIU_PROBE_REPO_ALT      a second owner/repo, for cross-repo tests
#   GIU_PROBE_REPO_PRIVATE  a repo the VERIFYING account cannot read (acl-test)
#   GIU_OP_ACCOUNT          1Password account shorthand (optional)
#   GIU_OP_ITEM             op:// path to the user_session cookie
#   GIU_OP_PAT_ITEM         op:// path to a second account's PAT (acl-test only)
#
# Alternatively export GIU_USER_SESSION directly and skip 1Password entirely.
#
# probe3 additionally expects three repos under $GIU_PROBE_OWNER, covering the shapes
# that break naive scrape-page selection. Override the names if yours differ:
#   GIU_PROBE_REPO_NAME      a normal repo with an open PR   (default giu-test-normal)
#   GIU_PROBE_REPO_EMPTY     a repo with zero commits        (default giu-test-empty)
#   GIU_PROBE_REPO_ALT_NAME  any second repo                 (default giu-test-alt)

: "${GIU_PROBE_REPO_NAME:=giu-test-normal}"
: "${GIU_PROBE_REPO_EMPTY:=giu-test-empty}"
: "${GIU_PROBE_REPO_ALT_NAME:=giu-test-alt}"

UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"

require() {
  local name="$1"
  if [ -z "${!name:-}" ]; then
    echo "error: $name is not set. See tests/probes/config.sh for what each probe needs." >&2
    exit 2
  fi
}

# Loads the session cookie into $US without printing it.
load_session() {
  if [ -n "${GIU_USER_SESSION:-}" ]; then
    US="$GIU_USER_SESSION"
    return
  fi
  require GIU_OP_ITEM
  local args=(read)
  [ -n "${GIU_OP_ACCOUNT:-}" ] && args+=(--account "$GIU_OP_ACCOUNT")
  args+=("$GIU_OP_ITEM")
  US=$(op "${args[@]}") || { echo "error: could not read the session cookie" >&2; exit 3; }
  [ -z "$US" ] && { echo "error: session cookie is empty" >&2; exit 3; }
}

# Emits a curl --config block carrying the cookies. Never places the value in argv.
# usage: CK [gh_sess]
CK() {
  printf 'header = "Cookie: user_session=%s; __Host-user_session_same_site=%s; logged_in=yes%s"\nuser-agent = "%s"\n' \
    "$US" "$US" "${1:+; _gh_sess=$1}" "$UA"
}
