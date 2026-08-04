# github-image-uploader — revised plan

**Status:** revised after adversarial review + empirical probes
**Date:** 2026-08-03
**Supersedes:** `1_initial_plan.md` (kept for the record; §2 protocol there is wrong in places)

## What changed and why

The initial plan was reviewed adversarially and produced four blockers. Rather than argue
them, the contested claims were measured (`tests/probes/probe2.sh`, `probe3.sh`). The
measurements changed the architecture.

### Measurement 1 — only PR pages carry the upload widget

| Page | HTTP | `<file-attachment>` | repo id | CSRF |
| --- | --- | --- | --- | --- |
| `test-repo/pull/1` | 200 | **1** | 1322272490 | **86** |
| `test-repo/issues/2` | 200 | 0 | – | 0 |
| `test-repo/issues/new` | 200 | 0 | – | 0 |
| `test-repo/compare/main...feature` | 200 | 0 | – | 0 |
| `test-repo` (root) | 200 | 0 | – | 0 |
| `test-repo-noissues/issues/new` | 404 | 0 | – | 0 |
| `test-repo-empty/issues/new` | 200 | 0 | – | 0 |

`/issues/new` — the initial plan's choice — carries nothing. It was never validated; the
spike had always scraped a PR page. **Blocker 1 confirmed.**

### Measurement 2 — one CSRF token serves many uploads

Three sequential policy POSTs on a single scraped token: `201`, `201`, `201`.
`_gh_sess` rotated on every response, so a real cookie jar is required, but the token
itself is not single-use. **Blocker 4's first half resolved.**

### Measurement 3 — the token is session-bound, not repo-bound

A token scraped from `test-repo/pull/1` successfully requested upload policies for
`test-repo-empty` (zero commits) and `test-repo-alt`, and completed a full
upload + finalize into `test-repo-alt` (`204`, then `200`, yielding a durable href).

**This is the decisive result.** The scrape page does not need to be in the target repo,
so:

- the `/issues/new` fallback-order problem disappears;
- empty and issues-disabled repos stop being special cases;
- fork PR pages carrying two repository IDs stop mattering, because the ID no longer
  comes from the page at all.

### Architecture consequence

| Concern | Initial plan | Revised |
| --- | --- | --- |
| `repository_id` | scraped from target repo page | `GET /repos/{owner}/{repo}` → `.id` |
| CSRF token | scraped from target repo page | scraped from **any** PR page the session can read |
| Empty / issues-disabled repos | fallback chain | not special |
| Fork PR ambiguity | unresolved hazard | eliminated |

Cost: a second credential (`gh` / `GITHUB_TOKEN`) for the REST lookup. Accepted — an
authoritative repo ID is the entire mitigation for §4's hazard, and a scraped ID was never
trustworthy.

## 1. Protocol (transcribed from working code, not paraphrased)

Per review Major 5, this section is a transcription of `tests/probes/upload.sh` +
`probe3.sh`, both of which have produced successful uploads. Every header below is sent.

**Common to all GitHub requests:** browser `User-Agent` (a stdlib default of
`Python-urllib/3.x` hits GitHub's *web* endpoints and is a known blocking risk), and cookies
`user_session`, `__Host-user_session_same_site` (same value), `logged_in=yes`, plus
`_gh_sess` once obtained. **Maintain a cookie jar updated from every response** — `_gh_sess`
rotates on each one.

### Step 0 — repository id

`GET https://api.github.com/repos/{owner}/{repo}` → `.id`. Authoritative. If a scraped
`data-upload-repository-id` is also available, cross-check and abort on mismatch.

### Step 1 — scrape a CSRF token

`GET <scrape page>` — a PR page. Capture `_gh_sess` from `Set-Cookie`. Extract:

```
<input type="hidden" value="<86 chars>" data-csrf="true" class="...upload-policy...">
```

Assert a plausible length range, not exactly 86 (Minor 12). **Assert the response is
authenticated** — an expired cookie returns HTTP 200 with a login page, which otherwise
surfaces as "extraction failed" and gets misdiagnosed as a GitHub DOM change (Major 8).
Check for a sign-in form and for own-login presence, as `probe.sh` does.

The old `data-upload-policy-authenticity-token` attribute is **gone**; this new location is
the single most fragile point in the system and is what the canary asserts on.

### Step 2 — upload policy

`POST https://github.com/upload/policies/assets`, multipart, with cookies and:

- `Accept: application/json`
- `X-Requested-With: XMLHttpRequest`
- `Origin: https://github.com`
- `Referer: <the exact scrape page URL>`

Fields: `authenticity_token`, `content_type`, `name`, `size`, `repository_id`.
`size` must be the true byte count — it is signed into the policy.

Accept **200 or 201**. Response keys: `upload_url`, `header`, `asset`, `form`,
`same_origin`, `asset_upload_url`, `upload_authenticity_token`,
`asset_upload_authenticity_token`.

**Do not use `asset.href` from this response** (Major 8). It exists before the asset does.
Only step 4's `href` counts.

**Branch on `same_origin`** (Major 6). Observed `false` → S3, no cookies. If `true`, bytes
go to GitHub and `header` must be applied. If that branch is not implemented, assert
`same_origin == false` and fail with an explicit "unexpected upload routing" message rather
than proceeding.

### Step 3 — storage upload

`POST` multipart to `upload_url`, sending every `form` key/value **in response order**, then
`file` **last**, with an explicit part content type (`file=@path;type=image/png`) — the
policy signs `content_type` and an untyped part risks a 403. No cookies. → **204**, empty.

### Step 4 — finalize

`PUT https://github.com<asset_upload_url>` with cookies, `Accept: application/json`,
`Origin: https://github.com`, `Referer: <scrape page>`, field
`authenticity_token = asset_upload_authenticity_token`. → **200**, `{id, name, size,
content_type, href}`.

`href` = `https://github.com/user-attachments/assets/<uuid>` — durable, permanent.
A file without a 200 here is a total failure for that file.

### Rendering

GitHub rewrites the stored URL at render time into a per-viewer signed URL on
`private-user-images.githubusercontent.com` (JWT, ~300s). No camo. **Never store the signed
URL.**

## 2. Threat model

Two credentials, two distinct exposures. The initial plan only considered the first.

### 2a. The cookie

`user_session` is strictly more powerful than a PAT: password change, token minting, action
across every org. Controls:

- A `Secret` wrapper type whose `__repr__`/`__str__` return `<redacted len=N>`, with the raw
  value reachable only via `.reveal()`, called at exactly **one** site (header construction).
  Structural, not discipline-dependent (Major 9).
- Never in `argv`. Never in environment passed to children.
- `--verbose` prints statuses and lengths, never headers or bodies.
- Live tests must not run under `pytest --showlocals`; `http.client` debuglevel is banned.
- Config/cache files mode `0600`.

### 2b. `render` is a file-read-and-publish primitive — **Blocker 3**

This is the finding the initial plan missed entirely. `render` reads paths out of a markdown
file and publishes their contents to GitHub. If that markdown is attacker-influenced — a PR
body, an issue, a file in a cloned repo under review — then:

```markdown
![build log](../../../..~/.ssh/id_rsa)
![shot](~/.aws/credentials)
```

…exfiltrates those files to a repo the attacker can read. The Claude Code allow rule is
precisely what removes the human from this loop, and uploads to repos the uploader does not
own are proven to work.

Mandatory controls, all default-on:

1. **Path confinement.** Reject absolute paths. Resolve relative to the markdown file's
   directory and reject anything escaping that tree after symlink resolution. Opt out only
   via explicit `--allow-root DIR`.
2. **Content allowlist by magic bytes**, not extension: PNG, JPEG, GIF, WebP. SVG is
   rejected — GitHub does not accept it and agents emit it readily.
3. **Local size cap** before the policy POST (GitHub's image cap is 10 MB).
4. **Refuse to follow symlinks** out of the tree.

The allow rule must not be recommended until 1–3 ship. This ordering is a hard dependency,
stated in the README and the skill.

## 3. The wrong-repo hazard

Assets are ACL'd by `repository_id`. Upload against A, post into B: renders for the
uploader, 404s for everyone else. Silent, self-checks pass, only a teammate notices.

Per Major 7, the tool cannot fully fix this because **it never sees the posting step** —
that is a separate `gh pr comment` call. Mitigations, in order of strength:

1. **`--attach-to <pr-or-comment-url>`** (preferred where applicable): the tool derives the
   repo *from the URL it is posting to* and does the posting itself. The only design where
   the mismatch is structurally impossible.
2. **Provenance in output**: emit `<!-- github-image-uploader: repo=<owner/name> assets=N -->`
   into rendered markdown. Invisible on GitHub, mechanically checkable.
3. **`render --json`** reporting repo, per-file href, and count, so the posting step can
   assert agreement.
4. Mandatory `--repo`, authoritative REST id, `(repo_id, sha256)` cache key with TTL.
5. **Cross-user verification in the test suite**, as a second identity — never as the
   uploader, who can always read their own uploads and would pass unconditionally.

Note the residual: a fork workflow where the agent passes the fork as `--repo` and posts
upstream still breaks, and only mitigation 1 catches it.

## 4. CLI surface

`bin/github-image-uploader`, single-file Python 3, stdlib only.

```
render   --repo <owner/repo> <file.md> (-o OUT | --in-place) [--profile P]
         [--json] [--dry-run] [--allow-root DIR]
upload   --repo <owner/repo> <file...> [--profile P] [--json]
attach   --to <pr-url> <file.md>                    # derives repo from URL, posts directly
doctor   [--repo <owner/repo>] [--profile P]
profiles
```

### `render` semantics

- Output target is **required** — `-o` or `--in-place`, error if neither (review Q2). No
  silent default. `--in-place` writes atomically via `os.replace` and leaves a `.bak`.
- **Atomic on the file, incremental on the work** (review Q3): upload everything first; only
  if every upload succeeds, rewrite and write output. On any failure, write nothing and exit
  non-zero with per-file status. Successful uploads are still persisted to cache, so a
  re-run costs nothing. No `--partial` in this phase.
- **Any local path that does not resolve to an existing file is a hard error**, listing all
  offenders. This converts every future parser bug into a visible failure instead of a
  broken image in a PR.

### Markdown rewriting (Major 11)

Two phases, no single regex over the document:

1. **Mask** fenced code (``` and ~~~), indented code blocks, inline code spans, HTML
   comments, and backslash-escaped `\![`.
2. **Parse destinations CommonMark-style**: balanced parens, `<...>` form, optional
   `"title"` / `'title'` / `(title)`, percent-decoding, nested brackets in alt text. Strip
   and preserve `#gh-dark-mode-only` / `#gh-light-mode-only` fragments — common on GitHub.
   Use `html.parser` for `<img>`, not a regex; handle unquoted and single-quoted attrs.

Out of scope, detect-and-warn: reference-style links, `srcset`, `<picture><source>`,
`<a href="local"><img>` (the anchor href would be left dangling).

## 5. Profiles

`~/.github-image-uploader/config.json`, mode `0600`.

```json
{
  "default_profile": "work",
  "profiles": {
    "work": {
      "repos": ["otherorg/*"],
      "expected_login": "the uploading account",
      "scrape_page": "https://github.com/owner/some-repo/pull/1",
      "credential": {
        "op": { "account": "example.1password.com",
                "item": "op://Private/github-session/value" },
        "env": "GIU_USER_SESSION"
      }
    }
  }
}
```

Resolution (replacing the initial plan's self-contradictory rules, Major 10):

1. Explicit `--profile` **wins outright**, bypassing the glob check, with a stderr warning if
   the repo is outside its patterns. (The initial plan's rules 1 and 4 contradicted here.)
2. Otherwise, **most-specific matching glob wins** — not declaration order, which was an
   invisible dependency on JSON key ordering.
3. **Ambiguity is an error**, not a silent pick: "`x/y` matches profiles `a` and `b`; pass
   `--profile`."
4. `default_profile` applies only when nothing matches, and is **exempt** from the glob check
   — otherwise it is dead code, as it was in the initial plan's example.

`expected_login` is asserted on every run: the session's actual login must match, which
cheaply catches a rotated cookie, a mis-pathed item, or the wrong account entirely.

`scrape_page` is per-profile and defaults to the target repo's most recent PR when one
exists (via REST). Because the token is session-bound, any readable PR page works — this is
what makes empty repos a non-problem.

### Credential loading

- `env` is checked **first** (non-interactive path — the canary has nobody to tap Touch ID).
- `op` is the human default, invoked lazily with a **hard timeout**. This session lost two
  minutes to `op` blocking forever on an unanswered biometric prompt.
- Three distinct failures with three distinct messages: *1Password account not signed in*
  (unlock the app), *item not found* (check the path), *cookie rejected by GitHub* (refresh
  the item). They have different fixes and must not collapse into one error.

## 6. Robustness (Major 8)

- **Timeouts on every HTTP call and on `op`.** No unbounded blocking anywhere.
- **Atomic cache writes** (`os.replace`) plus a lock file — concurrent agents rendering two
  PRs would otherwise corrupt a shared cache.
- **Cache key** `(repo_id, sha256)` with a TTL; repo IDs can be recycled by delete/recreate.
  Normalize repo names to lowercase (GitHub is case-insensitive; the cache is not).
- **Redirects**: follow same-host; a redirect to `/login` is an *auth* failure, not a scrape
  failure.
- **Serialize uploads** with light pacing and honor `Retry-After`. These are web endpoints
  with no `X-RateLimit` contract; a 20-image burst risks abuse detection against the whole
  account.
- **Exit codes**: `0` ok, `1` upload/network failure, `2` usage/config error, `3` auth
  failure, `4` policy/validation rejection (path confinement, type, size).

## 7. The Claude skill

`claude/skill/SKILL.md`, copied to `~/.claude/skills/<name>/` or a project `.claude/skills/`.

Body priority:

1. Use `render` on a markdown file; never hand-place URLs.
2. Pass the repo you are **posting to** — with the symptom stated ("renders for you, 404s for
   everyone else").
3. `command not found` → tell the human to add `~/projects/github-image-uploader/bin` to
   `PATH`, with the exact line.
4. Never store or reuse a `private-user-images` URL; it expires in ~5 minutes.
5. When listing PR reviews, filter to `body != ""` — posting a diff-line comment creates an
   empty shadow review that otherwise looks like a missing image.
6. `doctor` first when anything fails.
7. Rendering someone else's markdown publishes the files it references — do not run `render`
   over untrusted content outside a confined tree.

## 8. Testing

Repos: `owner/{test-repo, test-repo-noissues, test-repo-empty, test-repo-alt}`.
`a second account` (machine account, read access) is the second identity.

**Offline (CI, no credentials)** — the bulk:
markdown rewriting against the full Major 11 input list; path-confinement escapes; magic-byte
sniffing; profile resolution incl. ambiguity and `default_profile`; cache keying and TTL;
`Secret` redaction; exit codes. Extraction is unit-tested against **checked-in redacted HTML
fixtures** for each page shape, refreshed by the canary.

**Live (gated by env var)** — the four-step protocol, N=1/5/20 multi-image runs, and
cross-user verification: fetch `body_html` as `a second account`, extract the signed URL, assert 200
plus image bytes.

**Still unverified, and the first live test to write:** that an asset is ACL'd to the repo in
the *policy request* rather than the *scrape* page's repo. Everything to date renders for the
uploader, who can read both. Needs `a second account`'s PAT plus differential repo access.

**Fork case:** fork `test-repo-alt` to `a second account`, open a cross-fork PR, confirm the
REST-id approach is unaffected. Needs the PAT; does not block implementation.

## 9. Out of scope this phase

Object-storage fallback backend; the scheduled canary itself (`doctor` is its guts);
downstream toolchain integration; video/non-image attachments; `--partial` rendering.

## 10. Deliverables

1. `bin/github-image-uploader`
2. `claude/skill/SKILL.md`
3. `docs/` — this plan + a protocol reference
4. `tests/` — offline suite, gated live suite, probes
5. `README.md` — install, PATH, profiles, and the permission-rule ordering dependency
