# github-image-uploader — initial plan

**Status:** draft for review
**Date:** 2026-08-03

## 1. Problem

Agents doing automated QA and code review produce screenshots as evidence. That evidence
needs to appear inline in GitHub PR descriptions, comments, and reviews. GitHub has no
public API for attachments, and every other hosting option fails at least one requirement:

- External hosts (S3/R2/self-hosted) are proxied through GitHub's **camo**, which fetches
  anonymously — so the image must be publicly reachable to render at all.
- `raw.githubusercontent.com` on a private repo fails for the same reason.
- Committing evidence to git renders inline only when viewing a *file*, not in PR bodies,
  and puts binaries in history.

The only mechanism that is simultaneously **private** and **inline** is GitHub's own
attachment store — the thing drag-and-drop in the web UI produces. This tool drives that
flow programmatically.

### Validated by spike (2026-08-03)

The full flow was proven end to end against `owner/private-repo` and `owner/test-repo-alt`:

| Question | Result |
| --- | --- |
| Can attachments be minted programmatically? | Yes — HTTP 201 / 204 / 200 |
| Works against a repo the uploader doesn't own? | Yes |
| Renders in PR description / comment / review / diff-line comment? | Yes, all four |
| Publicly accessible? | No — anonymous fetch returns 404 |
| Visible to a different user with **read** access? | Yes (verified as `a second account`) |
| SAML SSO interference? | N/A on the plan tier in use; SAML requires Enterprise Cloud |

## 2. The protocol

Four steps. Steps 2–4 must share one process: the CSRF token is bound to the `_gh_sess`
cookie that rendered the page it came from.

### Step 1 — scrape CSRF from a page in the target repo

`GET https://github.com/<owner>/<repo>/issues/new` with cookies
`user_session`, `__Host-user_session_same_site` (same value), `logged_in=yes`.

Capture the `_gh_sess` cookie GitHub sets on the response. Extract from the HTML:

- `<file-attachment ... data-upload-repository-id="<id>" data-upload-policy-url="/upload/policies/assets">`
- a sibling `<input type="hidden" value="<token>" data-csrf="true" class="...upload-policy...">` — 86 chars

> The old `data-upload-policy-authenticity-token` attribute documented in blog posts is
> **gone**. This extraction is the most fragile part of the system and is what the canary
> must assert on.

Reading `data-upload-repository-id` off the page is strictly better than passing an ID:
it is self-verifying and cannot silently disagree with the repo we scraped.

### Step 2 — request an upload policy

`POST https://github.com/upload/policies/assets` (multipart), cookies incl. `_gh_sess`,
headers `Accept: application/json`, `X-Requested-With: XMLHttpRequest`, `Origin`, `Referer`.

Fields: `authenticity_token`, `content_type`, `name`, `size`, `repository_id`.
`size` must equal the real byte count — it is signed into the policy.

→ **201** with keys: `upload_url`, `header`, `asset`, `form`, `same_origin`,
`asset_upload_url`, `upload_authenticity_token`, `asset_upload_authenticity_token`.
`asset.href` already contains the final durable URL.

### Step 3 — upload bytes to storage

`POST` multipart to `upload_url`
(`https://github-production-user-asset-*.s3.amazonaws.com`), sending every key/value in
`form` **in order**, then `file`. → **204**, empty body. No cookies (S3, not GitHub).

### Step 4 — finalize

`PUT https://github.com<asset_upload_url>` with field `authenticity_token` =
`asset_upload_authenticity_token`, cookies, `Accept: application/json`. → **200** with
`{id, name, size, content_type, href}`.

`href` = `https://github.com/user-attachments/assets/<uuid>` — durable, never expires.

### Rendering behavior

At render time GitHub rewrites the stored `user-attachments` URL into a **per-viewer signed
URL** on `private-user-images.githubusercontent.com` carrying a JWT valid ~300 seconds. No
camo. **Never store the signed URL** — only the canonical `user-attachments` one.

## 3. The defining hazard

Assets are ACL'd by `repository_id`. Upload against repo A and post into repo B and the
image renders perfectly **for you** (you can read both) and 404s for everyone else. It is
silent, it passes every self-check, and only a teammate would ever notice.

Design consequences, non-negotiable:

- `--repo` is **mandatory**; there is no inferred default.
- The repository ID is **read from the scraped page**, never supplied by the caller.
- The cache is keyed by **`(repo, sha256)`**, never `sha256` alone.
- The skill documentation states this hazard prominently.

## 4. CLI surface

`bin/github-image-uploader` — single-file Python 3 (stdlib only), no build step.

### `render` — the primary mode

```
github-image-uploader render --repo <owner/repo> <file.md> [-o out.md | --in-place]
                             [--profile NAME] [--dry-run]
```

Rewrites every local image reference in a markdown file to an attachment URL and writes the
result. Agents author normal markdown with local paths; one command resolves them all.

- Matches `![alt](path)` and `<img src="path">`.
- Skips anything already `http://`, `https://`, `data:`.
- Relative paths resolve against **the markdown file's directory**.
- Alt text, ordering, and all other content preserved byte-for-byte.
- Duplicate files (same sha) upload once.
- Idempotent: re-running an already-rendered file is a no-op.
- `--dry-run` prints what would be uploaded, uploads nothing.

Rationale for rewriting a document rather than returning URLs: the agent never maintains a
URL→position mapping, which is exactly where LLM-composed markdown goes wrong — right
number of images, wrong order, evidence attributed to the wrong finding. The source file
is also valid markdown on its own, so it renders locally and doubles as the QA artifact.

### `upload` — the escape hatch

```
github-image-uploader upload --repo <owner/repo> <file...> [--profile NAME] [--json]
```

Uploads files, prints `{"<path>": "<href>"}`. For agents constructing a body
programmatically (e.g. a diff-line review comment). Documented as secondary.

### `doctor` — diagnostics

```
github-image-uploader doctor [--repo <owner/repo>] [--profile NAME]
```

Checks: config parses, `op` present and signed in, cookie readable (reports **length only**),
session authenticates, scrape page reachable, CSRF extractable, repo ID matches. Prints a
per-check PASS/FAIL. This is what an agent runs when something breaks, and what the canary
runs on a schedule.

### `profiles` — list configured profiles and their repo patterns

## 5. Profiles

`~/.github-image-uploader/config.json`, mode `0600`:

```json
{
  "default_profile": "personal",
  "profiles": {
    "personal": {
      "description": "personal + org repos",
      "repos": ["myuser/*", "myorg/*"],
      "onepassword": {
        "account": "example.1password.com",
        "item": "op://Private/github-session/value"
      }
    },
    "work": {
      "repos": ["otherorg/*"],
      "onepassword": {
        "account": "example.1password.com",
        "item": "op://Private/github-session-work/value"
      }
    }
  }
}
```

Resolution order:

1. `--profile NAME` wins outright.
2. Otherwise first profile whose `repos` globs match `--repo` (declaration order).
3. Otherwise `default_profile`.
4. If the chosen profile's patterns do **not** match `--repo`, fail loudly rather than
   guessing — a wrong-account upload produces the silent-404 failure from §3.

Glob patterns rather than exact repo lists: exact lists go stale the moment a repo is
added, and a stale list either blocks valid work or silently routes to the wrong account.

`op read --account <account> "<item>"` is invoked lazily, at point of use, once per run.
The value is held in memory only.

## 6. Security

The credential is a browser `user_session` cookie — **strictly more powerful than any PAT**.
It can change the password, mint tokens, and act across every org the account belongs to.

- Never written to disk, never logged, never placed in `argv` (visible in `ps`).
- Passed to subprocesses via stdin or environment, never command line.
- All error paths and tracebacks redact anything cookie-shaped.
- Config and cache files created with mode `0600`.
- `--verbose` prints lengths and status codes, never values.
- Cookie rotation surfaces as a clear "session expired, refresh the 1Password item"
  message, not a stack trace.

### Claude Code permission interaction

Running this tool replays a session credential, which trips the auto-mode classifier — the
spike hit this repeatedly. Without an allow rule, every agent using the skill bounces back
to the human for a manual `!` run, defeating the automation. The skill ships with the
recommended `~/.claude/settings.json` rule scoped to this one command path, and documents
that the human must opt in deliberately.

## 7. The Claude skill

`claude/skill/SKILL.md`, installable by copying to `~/.claude/skills/<name>/` (user-wide) or
a project's `.claude/skills/`.

Frontmatter `name` + `description`; the description must trigger on "attach screenshot to
PR", "post image to GitHub", "add screenshots to PR description/comment/review".

Body covers, in priority order:

1. **Use `render` on a markdown file. Do not hand-place URLs.**
2. **Pass the repo you are posting to** — the §3 hazard, stated plainly with its symptom.
3. Command-not-found → tell the human the `bin/` directory needs adding to `PATH`,
   with the exact line to add. (Explicitly requested.)
4. Never store or reuse a `private-user-images` signed URL; it expires in ~5 minutes.
5. When listing PR reviews, filter to `body != ""` — posting a diff-line review comment
   creates an empty shadow review that will otherwise look like a missing image.
6. `doctor` is the first move when anything fails.

## 8. Testing

Existing: `owner/test-repo-alt` (normal repo, `a second account` has read access).

Three new private repos in `the test org`, chosen to break the scrape-page fallback:

| Repo | Shape | What it proves |
| --- | --- | --- |
| `test-repo-noissues` | Issues **disabled** | `/issues/new` 404s → fallback path works |
| `test-repo-empty` | No commits, no issues, no PRs | Degenerate case fails with a clear message |
| `test-repo` | README + open PR | Happy path, and `render` end to end |

Automated tests (`tests/`) split by whether they need the network:

- **Offline, no credential** — markdown rewriting (all reference forms, relative path
  resolution, idempotency, already-http skip), profile resolution and glob matching, cache
  key construction, config validation, secret redaction. This is the bulk and runs in CI.
- **Live, credentialed** — the four-step protocol against `the test org`, plus cross-user
  verification using `a second account`'s PAT. Gated behind an env var; these are what the canary
  runs.

Cross-user verification reuses the spike's approach: fetch `body_html` as the second
identity, extract the signed `private-user-images` URL, fetch it, assert 200 + image bytes.

## 9. Out of scope for this phase

- Object-storage fallback backend (path 3) — design so it can be added; do not build it.
- The scheduled canary — `doctor` provides its guts; wiring the schedule comes later.
- integration with the calling toolchain.
- Video/non-image attachments.
- Reference-style markdown links (`![a][1]`) — detect and warn rather than mis-handle.

## 10. Deliverables

1. `bin/github-image-uploader` — single-file Python 3 CLI.
2. `claude/skill/SKILL.md` — installable skill.
3. `docs/` — this plan, plus a protocol reference capturing §2 verbatim.
4. `tests/` — offline suite plus gated live suite.
5. Three test repos in `the test org`.
6. `README.md` — install, PATH setup, profile config, permission rule.

## 11. Open questions for review

1. Is `/issues/new` the right scrape page, and what is the correct fallback order for a repo
   with issues disabled? Candidates: an existing PR, `/compare`, the repo root.
2. Should `render` default to stdout, require `-o`, or require an explicit `--in-place`?
   Silent in-place rewriting of an agent's file is destructive if the upload half-fails.
3. On partial failure — 3 of 5 images uploaded — does it write a partially-rendered file,
   or fail atomically leaving the source untouched?
4. Is reading `repository_id` from the scraped page sufficient protection against §3, or
   should there be an explicit post-upload verification step?
