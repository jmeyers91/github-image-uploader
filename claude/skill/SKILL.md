---
name: github-images
description: Attach screenshots and images to GitHub pull requests, comments, and reviews. Use when posting a PR description, comment, or review that should show images — QA evidence, screenshots proving a bug, before/after shots, diagrams. Also use when asked to "add screenshots to a PR", "post an image to GitHub", or "include evidence in a review".
---

# Attaching images to GitHub

GitHub has no public API for attachments, and images hosted anywhere else either fail to
render (GitHub's camo proxy fetches anonymously, so private hosts 404) or must be public.
The `github-image-uploader` CLI drives GitHub's own attachment flow — the same one
drag-and-drop uses — producing images that are **private to people who can read the repo**
and render inline.

## Two rules that matter

**1. Uploading is publishing, and it cannot be undone.** The asset is permanent. Deleting
the comment does **not** unpublish it — verified: the image still serves after its comment
is deleted. So publishing evidence containing secrets, tokens, credentials, customer data,
or OAuth parameters is irreversible. Check what is in a screenshot *before* rendering it,
not after posting.

**2. Images are access-controlled by the repository they were uploaded against.** Upload
against the wrong repo and the images render perfectly *for you* and are **invisible to
everyone else** — verified behaviour, not a theory. You will never notice this yourself.
Prefer `attach`, which derives the repository from the URL it posts to and makes the
mismatch impossible.

## Unattended runs: do not publish

If you are running unattended — an overnight job, a scheduled task, anything with no human
watching — **write the report with local image paths and stop.** Do not run `attach` or
`render`. Publishing is a supervised step, because it is permanent and because a human
needs to have looked at the screenshots first.

You can still validate your own work with no credential and no upload:

```bash
github-image-uploader render --repo OWNER/REPO report.md -o /dev/null --dry-run --json
```

That checks every path resolves, confinement holds, and every file is a real image within
the size cap, and prints exactly which files *would* be published — which is the list a
human uses to decide what needs cropping or redacting. Nothing is uploaded and no
credential is read.

If a supervised run fails to post — a scrape failure, an expired cookie — **do not retry
and do not work around it.** The rendered markdown is preserved; report what happened and
stop.

## Preferred: write markdown, let the tool post it

Author normal markdown with **local image paths**, images where they belong:

```markdown
## QA evidence

Login succeeds after the fix:
![Login success](evidence/003-login-ok.png)

Expired tokens now show an error instead of a blank page:
![Expired token](evidence/007-expired.png)
```

Then post it:

```bash
github-image-uploader attach --to https://github.com/OWNER/REPO/pull/123 report.md
github-image-uploader attach --to https://github.com/OWNER/REPO/issues/45 report.md
github-image-uploader attach --to https://github.com/OWNER/REPO/pull/123 report.md --as review
```

The repo is taken from `--to`, so uploads and posting can never disagree.

**Re-running? Always pass `--marker`.** Follow-up rounds of the same report would
otherwise stack duplicate comments. With a marker, a re-run edits the existing comment in
place:

```bash
github-image-uploader attach --to <pr-url> report.md --marker qa-report
```

Pick a marker that names the *kind* of comment (`qa-report`, `code-review`), one per PR.

**`--as description` replaces the entire PR body**, discarding the test plan or checklist
already there. It refuses unless you also pass `--replace-body`. Do not reach for that
flag to work around the refusal — the safe move is `--as comment`, or read the existing
body, compose the combined text yourself, and then post it.

## When you must post it yourself

If you need `gh` to do the posting (a diff-line review comment, say), render first:

```bash
github-image-uploader render --repo OWNER/REPO report.md -o report.final.md
gh pr comment 123 --repo OWNER/REPO --body-file report.final.md
```

`--repo` must be **the repo you are posting to**, not the repo you are working in. These
differ in fork workflows, and that is exactly when this goes wrong.

For a single URL to drop into a body you are constructing programmatically:

```bash
github-image-uploader upload --repo OWNER/REPO shot.png --json
```

## Rules

- **Never hand-place URLs across several images.** Use `render`/`attach` on a document.
  Composing markdown from a list of URLs is how images end up under the wrong headings.
- **Never store or reuse a `private-user-images.githubusercontent.com` URL.** Those are
  per-viewer and expire in about 5 minutes. The durable URL is
  `https://github.com/user-attachments/assets/<uuid>` — that is what gets stored, and the
  tool handles it.
- **Only PNG, JPEG, GIF and WebP.** SVG is rejected by GitHub; convert to PNG first.
  10 MB cap per image.
- **`render` publishes the files a document references.** Do not run it over markdown you
  did not write — a hostile document can reference `../../.ssh/id_rsa`. The tool refuses
  paths outside the document's directory; do not defeat that with `--allow-root` on
  untrusted input.
- **When listing PR reviews, filter to `body != ""`.** Posting a diff-line review comment
  creates an empty shadow review; treating it as real makes a successful post look like a
  missing image.

## When something fails

Run `github-image-uploader doctor --repo OWNER/REPO` first. It checks config, token,
repository id, credential readability, and CSRF extraction, and says which one broke.

Exit codes: `0` ok · `1` upload/network · `2` usage/config · `3` auth · `4` rejected file
(path, type, size).

**`command not found: github-image-uploader`** — the CLI is installed but not on `PATH`.
Tell the human:

> `github-image-uploader` isn't on my PATH. Add this to your shell profile:
> `export PATH="$HOME/projects/github-image-uploader/bin:$PATH"`

**`1Password ... not signed in` / timed out** — the desktop app is locked. Tell the human to
unlock it; the tool cannot answer a biometric prompt.

**`session cookie is expired`** — the stored `user_session` cookie needs replacing from a
browser. This is a human task; say so rather than retrying.

**`could not find the upload CSRF token`** — GitHub changed its markup. This is the known
fragile point. Report it; do not attempt to work around it.
