"""Offline tests — no credentials, no network.

Run:  python3 -m unittest discover -s tests -v
  or: pytest tests/

These cover the pure logic. Two of the three blockers found in review were parser
bugs that silently dropped images and exited 0, so the masking and destination-span
cases below are regression tests for real defects, not hypotheticals.
"""
import importlib.machinery
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
_loader = importlib.machinery.SourceFileLoader("giu", str(ROOT / "bin" / "github-image-uploader"))
_spec = importlib.util.spec_from_loader("giu", _loader)
giu = importlib.util.module_from_spec(_spec)
_loader.exec_module(giu)

PNG = bytes.fromhex("89504e470d0a1a0a") + b"\x00" * 32
JPEG = b"\xff\xd8\xff" + b"\x00" * 32
GIF = b"GIF89a" + b"\x00" * 32
WEBP = b"RIFF" + b"\x00\x00\x00\x00" + b"WEBP" + b"\x00" * 32


def rewrite(src: str, href: str = "HREF") -> str:
    """Apply find_refs' spans the way do_render does."""
    mask = giu.build_mask(src)
    refs = giu.find_refs(src, mask)
    out, last = [], 0
    for r in refs:
        out.append(src[last:r.start])
        out.append(href)
        last = r.end
    out.append(src[last:])
    return "".join(out)


class TestDestinationSpans(unittest.TestCase):
    """Regression: spans were computed from the DECODED destination length but
    applied to raw source, so <...> and escaped forms emitted corrupted output."""

    def test_angle_bracket_form(self):
        self.assertEqual(rewrite("![a](<evidence/x.png>)"), "![a](HREF)")

    def test_angle_bracket_with_space(self):
        self.assertEqual(rewrite("![a](<evidence/my shot.png>)"), "![a](HREF)")

    def test_backslash_escape(self):
        self.assertEqual(rewrite(r"![a](evidence/my\ shot.png)"), "![a](HREF)")

    def test_title_preserved_with_space(self):
        self.assertEqual(rewrite('![a](evidence/x.png "cap")'), '![a](HREF "cap")')

    def test_balanced_parens_in_path(self):
        self.assertEqual(rewrite("![a](evidence/x(1).png)"), "![a](HREF)")

    def test_nested_brackets_in_alt(self):
        self.assertEqual(rewrite("![see [fig 1]](evidence/x.png)"),
                         "![see [fig 1]](HREF)")

    def test_html_quoted(self):
        self.assertEqual(rewrite('<img src="evidence/x.png" width="3">'),
                         '<img src="HREF" width="3">')

    def test_html_unquoted(self):
        self.assertEqual(rewrite("<img src=evidence/x.png>"), "<img src=HREF>")

    def test_html_single_quoted(self):
        self.assertEqual(rewrite("<img src='evidence/x.png'>"), "<img src='HREF'>")

    def test_multiple_refs_offsets_stay_valid(self):
        src = "![a](one.png) text ![b](<two.png>) more ![c](three.png)"
        self.assertEqual(rewrite(src), "![a](HREF) text ![b](HREF) more ![c](HREF)")


class TestMasking(unittest.TestCase):
    """Regression: over-masking meant refs were never DETECTED, so the
    unresolvable-path guard could not fire and images vanished at exit 0."""

    def test_list_item_continuation_is_not_code(self):
        src = ("# R\n\n1. Repro\n\n    ![a](evidence/a.png)\n\n"
               "2. Fixed\n\n    ![b](evidence/b.png)\n")
        self.assertEqual(len(giu.find_refs(src, giu.build_mask(src))), 2)

    def test_stray_prose_backticks_do_not_mask_document(self):
        src = "Press ` to open.\n\n![a](evidence/a.png)\n\nThen ` closes it.\n"
        self.assertEqual(len(giu.find_refs(src, giu.build_mask(src))), 1)

    def test_fenced_code_is_masked(self):
        src = "text\n\n```\n![x](a.png)\n```\n\n![real](b.png)\n"
        refs = giu.find_refs(src, giu.build_mask(src))
        self.assertEqual([r.dest for r in refs], ["b.png"])

    def test_tilde_fence_is_masked(self):
        src = "~~~\n![x](a.png)\n~~~\n\n![real](b.png)\n"
        self.assertEqual([r.dest for r in giu.find_refs(src, giu.build_mask(src))],
                         ["b.png"])

    def test_inline_code_span_is_masked(self):
        src = "use `![x](a.png)` here\n\n![real](b.png)\n"
        self.assertEqual([r.dest for r in giu.find_refs(src, giu.build_mask(src))],
                         ["b.png"])

    def test_html_comment_is_masked(self):
        src = "<!-- ![x](a.png) -->\n\n![real](b.png)\n"
        self.assertEqual([r.dest for r in giu.find_refs(src, giu.build_mask(src))],
                         ["b.png"])

    def test_true_indented_code_block_is_masked(self):
        src = "text\n\n    ![x](a.png)\n\nmore\n\n![real](b.png)\n"
        self.assertEqual([r.dest for r in giu.find_refs(src, giu.build_mask(src))],
                         ["b.png"])

    def test_audit_reports_masked_image_syntax(self):
        src = "```\n![x](a.png)\n```\n"
        self.assertEqual(len(giu.audit_masked(src, giu.build_mask(src))), 1)

    def test_escaped_bang_not_a_ref(self):
        src = r"\![a](evidence/a.png)"
        self.assertEqual(giu.find_refs(src, giu.build_mask(src)), [])


class TestUnsupportedForms(unittest.TestCase):
    def test_reference_style_definition_detected(self):
        src = "![shot][s]\n\n[s]: evidence/a.png\n"
        self.assertTrue(giu.detect_unsupported(src, giu.build_mask(src)))

    def test_remote_reference_definition_ignored(self):
        src = "![shot][s]\n\n[s]: https://example.com/a.png\n"
        self.assertFalse(giu.detect_unsupported(src, giu.build_mask(src)))

    def test_srcset_detected(self):
        src = '<img srcset="a.png 1x">'
        self.assertTrue(giu.detect_unsupported(src, giu.build_mask(src)))

    def test_source_element_detected(self):
        src = "<picture><source src=\"a.png\"></picture>"
        self.assertTrue(giu.detect_unsupported(src, giu.build_mask(src)))


class TestPathConfinement(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name) / "doc"
        (self.base / "evidence").mkdir(parents=True)
        (self.base / "evidence" / "a.png").write_bytes(PNG)
        self.outside = Path(self.tmp.name) / "secret.png"
        self.outside.write_bytes(PNG)

    def tearDown(self):
        self.tmp.cleanup()

    def test_normal_relative_path_allowed(self):
        got = giu.resolve_local("evidence/a.png", self.base, self.base)
        self.assertEqual(got[0], (self.base / "evidence" / "a.png").resolve())

    def test_parent_traversal_refused(self):
        with self.assertRaises(giu.Fail) as cm:
            giu.resolve_local("../secret.png", self.base, self.base)
        self.assertEqual(cm.exception.code, giu.EX_POLICY)

    def test_absolute_path_refused(self):
        with self.assertRaises(giu.Fail) as cm:
            giu.resolve_local(str(self.outside), self.base, self.base)
        self.assertEqual(cm.exception.code, giu.EX_POLICY)

    def test_percent_encoded_traversal_refused(self):
        with self.assertRaises(giu.Fail):
            giu.resolve_local("%2e%2e/secret.png", self.base, self.base)

    @unittest.skipIf(os.name == "nt", "symlinks need privileges on Windows")
    def test_symlink_escaping_tree_refused(self):
        link = self.base / "evidence" / "link.png"
        link.symlink_to(self.outside)
        with self.assertRaises(giu.Fail):
            giu.resolve_local("evidence/link.png", self.base, self.base)

    @unittest.skipIf(os.name == "nt", "symlinks need privileges on Windows")
    def test_symlinked_directory_escape_refused(self):
        (self.base / "out").symlink_to(self.outside.parent, target_is_directory=True)
        with self.assertRaises(giu.Fail):
            giu.resolve_local("out/secret.png", self.base, self.base)

    def test_allow_root_widens_deliberately(self):
        got = giu.resolve_local("../secret.png", self.base, Path(self.tmp.name))
        self.assertEqual(got[0], self.outside.resolve())

    def test_remote_urls_skipped(self):
        for u in ("https://x/a.png", "http://x/a.png", "data:image/png;base64,AA", "//x/a.png"):
            self.assertIsNone(giu.resolve_local(u, self.base, self.base))

    def test_fragment_split_out_and_returned(self):
        path, frag = giu.resolve_local("evidence/a.png#gh-dark-mode-only",
                                       self.base, self.base)
        self.assertEqual(frag, "#gh-dark-mode-only")
        self.assertTrue(path.name == "a.png")


class TestSniff(unittest.TestCase):
    def test_accepts_known_formats(self):
        for data, want in ((PNG, "image/png"), (JPEG, "image/jpeg"),
                           (GIF, "image/gif"), (WEBP, "image/webp")):
            self.assertEqual(giu.sniff(data, Path("x")), want)

    def test_svg_rejected_with_specific_message(self):
        for body in (b'<svg xmlns="http://www.w3.org/2000/svg"></svg>',
                     b'<?xml version="1.0"?><svg></svg>',
                     b'\n  <svg width="10"></svg>'):
            with self.assertRaises(giu.Fail) as cm:
                giu.sniff(body, Path("d.svg"))
            self.assertIn("SVG", str(cm.exception))

    def test_extension_does_not_override_content(self):
        with self.assertRaises(giu.Fail):
            giu.sniff(b"#!/bin/sh\nrm -rf /\n", Path("innocent.png"))


class TestProfiles(unittest.TestCase):
    CFG = {
        "default_profile": "fallback",
        "profiles": {
            "work": {"repos": ["acme/*"]},
            "narrow": {"repos": ["acme/specific-repo"]},
            "personal": {"repos": ["me/*"]},
            "fallback": {"repos": []},
        },
    }

    def test_most_specific_glob_wins(self):
        name, _ = giu.resolve_profile(self.CFG, "acme/specific-repo", None)
        self.assertEqual(name, "narrow")

    def test_wildcard_match(self):
        name, _ = giu.resolve_profile(self.CFG, "acme/other", None)
        self.assertEqual(name, "work")

    def test_default_used_when_nothing_matches(self):
        name, _ = giu.resolve_profile(self.CFG, "someone/else", None)
        self.assertEqual(name, "fallback")

    def test_explicit_profile_wins_even_outside_globs(self):
        name, _ = giu.resolve_profile(self.CFG, "someone/else", "work")
        self.assertEqual(name, "work")

    def test_unknown_explicit_profile_errors(self):
        with self.assertRaises(giu.Fail) as cm:
            giu.resolve_profile(self.CFG, "acme/x", "nope")
        self.assertEqual(cm.exception.code, giu.EX_USAGE)

    def test_equally_specific_match_is_ambiguous(self):
        cfg = {"profiles": {"a": {"repos": ["x/*"]}, "b": {"repos": ["x/*"]}}}
        with self.assertRaises(giu.Fail) as cm:
            giu.resolve_profile(cfg, "x/y", None)
        self.assertIn("pass --profile", str(cm.exception))


class TestCredentialGate(unittest.TestCase):
    def test_env_refused_without_allow_env(self):
        os.environ["GIU_TEST_COOKIE"] = "value"
        try:
            with self.assertRaises(giu.Fail) as cm:
                giu.load_credential({"credential": {"env": "GIU_TEST_COOKIE"}}, "p")
            self.assertEqual(cm.exception.code, giu.EX_AUTH)
        finally:
            del os.environ["GIU_TEST_COOKIE"]

    def test_env_allowed_when_opted_in(self):
        os.environ["GIU_TEST_COOKIE"] = "value"
        try:
            s = giu.load_credential(
                {"credential": {"env": "GIU_TEST_COOKIE", "allow_env": True}}, "p")
            self.assertEqual(s.reveal(), "value")
        finally:
            del os.environ["GIU_TEST_COOKIE"]


class TestSecret(unittest.TestCase):
    def test_never_renders_its_value(self):
        s = giu.Secret("hunter2-super-secret")
        for rendered in (repr(s), str(s), f"{s}", f"{s!r}", "%s" % s):
            self.assertNotIn("hunter2", rendered)
            self.assertIn("redacted", rendered)

    def test_value_available_only_via_reveal(self):
        self.assertEqual(giu.Secret("abc").reveal(), "abc")

    def test_cookie_header_injects_both_session_cookies(self):
        h = giu.Http(giu.Secret("COOKIEVAL")).cookie_header()
        self.assertEqual(h.count("COOKIEVAL"), 2)
        self.assertIn("logged_in=yes", h)

    def test_server_cannot_overwrite_session_cookies(self):
        http = giu.Http(giu.Secret("REAL"))
        http.jar["user_session"] = "ATTACKER"      # simulate a rogue Set-Cookie
        h = http.cookie_header()
        self.assertNotIn("ATTACKER", h)
        self.assertEqual(h.count("REAL"), 2)


class TestRepoAndUrlParsing(unittest.TestCase):
    def test_repo_lowercased(self):
        self.assertEqual(giu.normalise_repo("Owner/Repo-Name"), "owner/repo-name")

    def test_repo_accepts_full_url(self):
        self.assertEqual(giu.normalise_repo("https://github.com/a/b"), "a/b")

    def test_repo_rejects_bad_shape(self):
        for bad in ("justone", "a/b/c"):
            with self.assertRaises(giu.Fail):
                giu.normalise_repo(bad)

    def test_target_url_accepts_pull_and_issues(self):
        for url, kind in (("https://github.com/o/r/pull/12", "pull"),
                          ("https://github.com/o/r/issues/45", "issues")):
            m = giu.TARGET_URL_RE.match(url)
            self.assertIsNotNone(m)
            self.assertEqual(m.group("kind"), kind)

    def test_target_url_rejects_other_shapes(self):
        for bad in ("https://github.com/o/r", "https://gitlab.com/o/r/pull/1",
                    "https://github.com/o/r/commit/abc"):
            self.assertIsNone(giu.TARGET_URL_RE.match(bad))


class TestCache(unittest.TestCase):
    def test_key_includes_repo_so_assets_never_cross_repos(self):
        """The ACL follows the upload repo; a sha-only key would hand back a URL
        that is invisible to readers of the other repo."""
        self.assertNotEqual(giu.cache_key(1, "abc"), giu.cache_key(2, "abc"))

    def test_save_merges_concurrent_writers(self):
        with tempfile.TemporaryDirectory() as d:
            orig_dir, orig_path = giu.CONFIG_DIR, giu.CACHE_PATH
            giu.CONFIG_DIR, giu.CACHE_PATH = Path(d), Path(d) / "cache.json"
            try:
                giu.cache_save({"a": {"href": "1"}})
                giu.cache_save({"b": {"href": "2"}})     # a second run's view
                got = json.loads(giu.CACHE_PATH.read_text())
                self.assertEqual(sorted(got), ["a", "b"])
            finally:
                giu.CONFIG_DIR, giu.CACHE_PATH = orig_dir, orig_path


class TestMultipart(unittest.TestCase):
    def test_field_order_preserved(self):
        body, _ = giu.multipart([("one", "1"), ("two", "2"), ("three", "3")])
        text = body.decode()
        self.assertLess(text.index('name="one"'), text.index('name="two"'))
        self.assertLess(text.index('name="two"'), text.index('name="three"'))

    def test_filename_with_quote_or_newline_refused(self):
        for bad in ['a".png', "a\r\nb.png", "a\nb.png"]:
            with self.assertRaises(giu.Fail):
                giu.multipart([], [("file", bad, PNG, "image/png")])


if __name__ == "__main__":
    unittest.main()
