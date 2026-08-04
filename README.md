# github-image-uploader

Let AI coding agents put images into GitHub pull requests, comments, and reviews — the same
result as a human dragging a file into the web UI, but as a command.

Agents can already write a PR description, review a diff, or file a bug report. What they
cannot do is show you anything. An agent that takes a screenshot proving a regression, or
captures a failing UI state, has no way to get that image into the conversation — so the
evidence ends up as a filesystem path nobody opens, or as a placeholder a human fills in by
hand later. GitHub has no attachment API, and every workaround either breaks or makes your
screenshots public.

This closes that gap: one command turns a markdown file full of local image paths into a
posted comment with the images inline.

Working in Jira instead? [jira-image-uploader](https://github.com/jmeyers91/jira-image-uploader)
is this tool's twin — same idea, far less nonsense, because Jira actually has an
attachments API.

> **Unofficial.** GitHub has no public API for attachments. This drives the same endpoints
> the web UI uses, which are undocumented and can change without notice. It works today;
> it is not something GitHub supports or has promised to keep stable. See
> [How it works](#how-it-works) for the failure mode and how the tool reports it.

## Why this exists

GitHub renders markdown images through its **camo** proxy, which fetches the image URL
**anonymously** from GitHub's own servers. That single fact rules out most approaches:

| Approach | Private? | Renders inline? |
| --- | --- | --- |
| S3 / object storage / your own host | ✅ | ❌ camo fetches anonymously, so it must be public |
| `raw.githubusercontent.com` on a private repo | ✅ | ❌ same reason |
| Committing images into the repo | ✅ | ❌ not in PR bodies — only when viewing a file |
| Public bucket with unguessable URLs | ❌ | ✅ |
| **GitHub's own attachment store** | ✅ | ✅ |

Only the last one is both private and inline. Attachments are access-controlled to people
who can read the repository, and GitHub mints a short-lived per-viewer signed URL at render
time — no camo involved.

## Install

Requires Python 3.9+ (standard library only — no dependencies) and a GitHub API token via
`GITHUB_TOKEN` or the [`gh` CLI](https://cli.github.com/).

```bash
git clone <this-repo> github-image-uploader
export PATH="$PWD/github-image-uploader/bin:$PATH"    # add to your shell profile
github-image-uploader doctor
```

## Credentials

The upload endpoints authenticate with a browser **`user_session` cookie**. A personal
access token will not work — there is no token-based path.

> ⚠️ **That cookie is more powerful than any PAT.** It is your logged-in browser session:
> it can change your password, create tokens, and act across every organization you belong
> to. Store it in a password manager. Never put it in a repository, a shell profile, or a
> CI variable you would not also trust with your GitHub password.

Copy it from your browser: devtools → Application → Cookies → `github.com` → `user_session`.

Create `~/.github-image-uploader/config.json` (mode `0600`):

```json
{
  "default_profile": "personal",
  "profiles": {
    "personal": {
      "repos": ["myuser/*", "myorg/*"],
      "expected_login": "myuser",
      "scrape_page": "https://github.com/myorg/some-repo/pull/1",
      "credential": {
        "env": "GIU_USER_SESSION",
        "allow_env": false,
        "op": {
          "account": "my.1password.com",
          "item": "op://Private/github-session/value"
        }
      }
    }
  }
}
```

| Field | Meaning |
| --- | --- |
| `repos` | Glob patterns. Most specific match wins; an ambiguous match is an error. |
| `expected_login` | Asserted on every run, so a rotated or mis-pathed credential fails loudly instead of uploading as the wrong account. |
| `scrape_page` | Any pull request page your session can read. The CSRF token is session-bound rather than repo-bound, so this does **not** need to live in the repo you are uploading to. Defaults to the target repo's newest PR. |
| `credential` | `env` is checked first, then 1Password via `op`. |

**`env` requires `"allow_env": true`.** This gate is deliberate: when the credential comes
from a password manager, unlocking it is a human checkpoint standing between an automated
process and a permanent, irreversible upload. Exporting an environment variable should not
be enough to remove that checkpoint — editing config should. Turn it on where you have
consciously replaced the checkpoint with something else, such as a CI environment you
control.

Multiple profiles let different repositories use different GitHub accounts.

## Using it with coding agents

`claude/skill/` is a [Claude Code](https://docs.claude.com/en/docs/claude-code) skill that
teaches an agent when and how to use this tool. Install it by symlinking, so it tracks the
repo:

```bash
ln -s "$PWD/claude/skill" ~/.claude/skills/github-images
```

For other agent frameworks, `claude/skill/SKILL.md` is plain markdown — the guidance in it
is what matters, not the packaging.

The skill exists because three things about this tool are not discoverable by an agent, and
each produces a silent failure:

- **Uploading is permanent** — see below. An agent will cheerfully publish a screenshot
  containing a token.
- **Images are ACL'd to the repo they were uploaded against**, so an agent that uploads
  against the wrong repository produces images only it can see.
- **Re-running stacks duplicate comments** unless `--marker` is passed, and agents re-run
  constantly.

Give an agent the tool without the skill and you will hit all three.

### Unattended runs

If an agent runs with nobody watching — an overnight job, a scheduled task — it should
write its report with **local image paths and stop**. Publishing is a supervised step,
because it is irreversible and because a human should have looked at the screenshots first.

An unattended agent can still validate its own work with no credential and no upload:

```bash
github-image-uploader render --repo owner/repo report.md -o /dev/null --dry-run --json
```

That checks every path resolves and every file is a real image within the size cap, and
prints exactly which files *would* be published — the list a human reviews before anything
becomes permanent.

## Usage

```bash
# Post a markdown file containing local image paths.
# The repository is derived from the URL, so uploads and posting cannot disagree.
github-image-uploader attach --to https://github.com/owner/repo/pull/12 report.md
github-image-uploader attach --to https://github.com/owner/repo/issues/45 report.md
github-image-uploader attach --to https://github.com/owner/repo/pull/12 report.md --as review

# Re-runnable: the same marker edits the existing comment instead of adding another
github-image-uploader attach --to https://github.com/owner/repo/pull/12 report.md --marker ci-report

# Rewrite local image paths to attachment URLs and post it yourself
github-image-uploader render --repo owner/repo report.md -o report.final.md
gh pr comment 12 --repo owner/repo --body-file report.final.md

# Validate with no credential and no upload; prints exactly what WOULD be published
github-image-uploader render --repo owner/repo report.md -o /dev/null --dry-run --json

# Just get URLs
github-image-uploader upload --repo owner/repo shot.png --json

github-image-uploader doctor --repo owner/repo
github-image-uploader profiles
```

Write ordinary markdown with local paths — images where they belong:

```markdown
## Test failure

The login button renders off-screen at 320px:
![Login viewport bug](screenshots/001-login-320.png)

After the fix:
![Login fixed](screenshots/002-login-fixed.png)
```

`render` and `attach` rewrite every local image reference in place, upload each unique file
once, and leave remote URLs, code blocks, and comments untouched. The source file stays
valid markdown, so it renders locally too.

Exit codes: `0` ok · `1` upload/network · `2` usage/config · `3` auth · `4` rejected file.

## Publication is permanent

**Uploading is publishing, and it cannot be undone.** Deleting the comment does *not*
unpublish the asset — the image still resolves afterwards. There is no delete API.

Two consequences worth designing around:

- Check screenshots for secrets, tokens, credentials, personal data and URL parameters
  **before** rendering, not after posting. `render --dry-run --json` lists exactly which
  files would be published, loads no credential, and uploads nothing — use it as the
  review worklist.
- Deferring the *post* does not defer publication. A job that renders at 2am and posts at
  9am published the images at 2am. Unattended jobs should write reports with local image
  paths and leave publishing to a supervised step.

## The one hazard

Attachments are access-controlled by **the repository they were uploaded against**. Upload
against repository A and post the markdown into repository B, and the images render
perfectly *for you* and are invisible to everyone else. You cannot detect this yourself,
because you can read both.

`attach` makes it structurally impossible by deriving the repository from the destination
URL. `render` and `upload` require `--repo` explicitly and stamp a provenance comment into
the output so a mismatch is at least mechanically checkable.

## Security

`render` reads the files a markdown document references and publishes them. Over a document
you did not write, that is an exfiltration primitive:

```markdown
![build log](../../../../.ssh/id_rsa)
```

Defences, all on by default:

- Absolute paths refused
- Relative paths confined to the document's own directory, checked **after** symlink
  resolution
- Content type determined by **magic bytes**, not file extension — PNG, JPEG, GIF and WebP
  only (SVG is rejected; GitHub does not accept it)
- Size cap enforced locally before upload

`--allow-root` widens the confinement deliberately. Do not point it at untrusted input.

## Letting an agent run it without prompting

Add a permission rule scoped to the binary:

```json
{
  "permissions": {
    "allow": ["Bash(/path/to/github-image-uploader/bin/github-image-uploader:*)"]
  }
}
```

Understand what that grants: **any agent can then upload files to GitHub without asking
you first**, permanently. It is reasonable only because of the path confinement described
above — read that section before adding the rule, not after.

## How it works

Four steps against `github.com` (not the REST API), with a browser User-Agent and a cookie
jar updated from every response:

1. **Scrape** a pull request page for the upload CSRF token — a hidden input with
   `data-csrf="true"` and an `upload-policy` class. The token is bound to the session, not
   to a repository, so one scrape authorizes many uploads across many repositories.
2. **`POST /upload/policies/assets`** with the `repository_id` (from the REST API, which is
   authoritative) → a signed storage policy.
3. **`POST` the bytes** to the storage URL the policy names, sending its form fields in
   order with the file last.
4. **`PUT` the finalize URL** → a permanent
   `https://github.com/user-attachments/assets/<uuid>` URL.

Step 1 is the fragile part. GitHub has already moved this token once — an older attribute
name documented in various blog posts no longer exists. When it moves again, the tool fails
with an explicit message saying the markup changed rather than doing something silently
wrong, and `doctor` isolates which step broke.

`tests/probes/` contains the scripts used to discover and verify this behaviour; they are
the fastest way to re-establish what changed. `docs/` records the design, an adversarial
review of it, and the measurements that settled the open questions.

## Tests

```bash
python3 -m unittest discover -s tests -v
```

The offline suite needs no credentials and no network.

## License

MIT — see [LICENSE](LICENSE).
