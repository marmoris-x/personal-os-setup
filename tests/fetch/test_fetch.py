"""Tests for home/.claude/scripts/fetch.py with fake fetchers: no network, standard library only."""

import contextlib
import io
import json
import os
import re
import sys
import tempfile
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "home", ".claude", "scripts"))
sys.dont_write_bytecode = True

import fetch  # noqa: E402

LOGIN_MESSAGE = "login required - use playwright-cli with my logged-in Chrome"
LONG = " ".join(["word"] * 200)
BASE = "https://docs.example.com/guide/index.html"


def doc(body, title="A page"):
    return "<html><head><title>%s</title></head><body>%s</body></html>" % (title, body)


def page(body=LONG, status=200, url="", title="A page", content_type="text/html"):
    return fetch.Page(status, doc(body, title), url, content_type, 1)


def fake_extract(html, url):
    text = re.sub(r"(?s)<(script|style|title|form)\b.*?</\1>", " ", html)
    return " ".join(re.sub(r"<[^>]+>", " ", text).split())


class Fake:
    """A fetcher that answers from a table; `calls` keeps every address it was asked for."""

    def __init__(self, table=None, default=None):
        self.table = table or {}
        self.default = default
        self.calls = []

    def __call__(self, url):
        self.calls.append(url)
        answer = self.table.get(url, self.default)
        if answer is None:
            answer = page(status=404, body="not found")
        if isinstance(answer, Exception):
            raise answer
        return fetch.Page(answer.status, answer.html, answer.url or url,
                          answer.content_type, answer.requests)


class Case(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = os.path.join(tmp.name, "out")

    def run_fetch(self, argv, plain=None, browser=None):
        self.plain = plain or Fake()
        self.browser = browser or Fake(default=fetch.Page(None, "", "", "", 0))
        buffer = io.StringIO()
        self.pauses = []
        with contextlib.redirect_stdout(buffer), contextlib.redirect_stderr(buffer):
            code = fetch.run(argv, plain=self.plain, browser=self.browser,
                             extract=fake_extract, sleep=self.pauses.append)
        self.text = buffer.getvalue()
        return code

    def one(self, url, plain_page, browser_page=None, extra=()):
        plain = Fake(default=plain_page)
        browser = Fake(default=browser_page or plain_page)
        return self.run_fetch([url, "--out", self.out, *extra], plain, browser)

    def saved(self):
        if not os.path.isdir(self.out):
            return []
        return sorted(f for f in os.listdir(self.out) if f.endswith(".md"))

    def index(self):
        with open(os.path.join(self.out, "index.jsonl"), encoding="utf-8") as handle:
            return [json.loads(line) for line in handle]


class Verdicts(Case):
    def test_ok_page_is_saved_and_text_is_not_printed(self):
        self.assertEqual(0, self.one(BASE, page(body="secretmarker " + LONG)))
        self.assertEqual(1, len(self.saved()))
        self.assertNotIn("secretmarker", self.text)
        self.assertEqual("ok", self.index()[0]["verdict"])
        self.assertEqual([], self.browser.calls)

    def test_short_page_goes_to_browser_then_is_thin(self):
        self.assertEqual(5, self.one(BASE, page(body="only a few words here")))
        self.assertEqual(1, len(self.browser.calls))
        self.assertEqual("thin", self.index()[0]["verdict"])
        self.assertEqual(1, len(self.saved()))

    def test_block_page_exits_3_and_saves_nothing(self):
        blocked = page(body="Please verify you are human", title="Just a moment...")
        self.assertEqual(3, self.one(BASE, blocked))
        self.assertEqual([], self.saved())

    def test_status_403_is_a_block(self):
        self.assertEqual(3, self.one(BASE, page(status=403)))
        self.assertEqual([], self.saved())

    def test_browser_solves_a_block(self):
        self.assertEqual(0, self.one(BASE, page(status=403), page()))
        self.assertEqual("browser", self.index()[0]["via"])

    def test_missing_page_exits_4(self):
        self.assertEqual(4, self.one(BASE, page(status=404)))
        self.assertEqual([], self.saved())
        self.assertEqual([], self.browser.calls)

    def test_server_error_with_long_text_never_exits_0(self):
        self.assertEqual(4, self.one(BASE, page(status=500)))
        self.assertEqual([], self.saved())

    def test_network_error_exits_6(self):
        self.assertEqual(6, self.one(BASE, OSError("no route")))
        self.assertEqual([], self.browser.calls)

    def test_binary_content_exits_6(self):
        self.assertEqual(6, self.one(BASE, page(content_type="application/pdf")))
        self.assertEqual([], self.saved())

    def test_plain_text_file_is_kept_as_delivered(self):
        text = "# Title\n\n<not a tag> " + LONG
        answer = fetch.Page(200, text, "", "text/plain; charset=utf-8", 1)
        self.assertEqual(0, self.one("https://docs.example.com/llms.txt", answer))
        with open(os.path.join(self.out, self.saved()[0]), encoding="utf-8") as handle:
            self.assertEqual(text, handle.read())

    def test_long_article_that_quotes_a_marker_is_ok(self):
        self.assertEqual(0, self.one(BASE, page(body="access denied " + LONG + " " + LONG)))


class BlankLinesInCode(unittest.TestCase):
    def convert(self, html):
        """to_markdown with a stand-in that, like Trafilatura, drops every empty line."""
        def extract(source, **options):
            text = re.sub(r"</?pre[^>]*>", "\n```\n", source)
            return "\n".join(line for line in re.sub(r"<[^>]+>", "", text).split("\n")
                             if line.strip())

        fake = types.SimpleNamespace(extract=extract)
        with mock.patch.dict(sys.modules, {"trafilatura": fake}):
            return fetch.to_markdown(html, BASE)

    def test_blank_lines_inside_a_block_stay(self):
        html = "<p>a</p>\n\n<pre><code>one\n\n  two\n\n\nthree</code></pre>"
        self.assertEqual("a\n```\none\n\n  two\n\n\nthree\n```", self.convert(html))

    def test_a_blank_line_between_highlighter_tags_stays(self):
        html = '<pre><span class="a">one</span>\n<span\nclass="b"></span>\n<b>two</b></pre>'
        self.assertEqual("```\none\n\ntwo\n```", self.convert(html))

    def test_no_blank_line_is_added_at_the_edges_or_outside_code(self):
        html = "<pre>\n\none\n\n</pre>\n\n<p>b</p>"
        self.assertEqual("```\none\n```\nb", self.convert(html))


class Decoding(unittest.TestCase):
    TEXT = "Geschützte Würde"

    def test_charset_of_the_header(self):
        self.assertEqual(self.TEXT, fetch.decode_body(self.TEXT.encode("latin-1"),
                                                      "text/html; charset=ISO-8859-1"))

    def test_charset_of_the_meta_tag(self):
        raw = ('<meta http-equiv="content-type" content="text/html; charset=iso-8859-1">' + self.TEXT)
        self.assertIn(self.TEXT, fetch.decode_body(raw.encode("latin-1"), "text/html"))

    def test_no_charset_utf8_and_latin1(self):
        self.assertEqual(self.TEXT, fetch.decode_body(self.TEXT.encode("utf-8"), "text/html"))
        self.assertEqual(self.TEXT, fetch.decode_body(self.TEXT.encode("cp1252"), ""))

    def test_unknown_charset_name(self):
        self.assertEqual("abc", fetch.decode_body(b"abc", "text/html; charset=made-up"))


class LoginWalls(Case):
    def check_login(self, code):
        self.assertEqual(7, code)
        self.assertIn(LOGIN_MESSAGE, self.text)
        self.assertEqual([], self.saved())

    def test_redirect_to_a_login_page(self):
        answer = page(url="https://example.com/login?next=%2Fguide")
        self.check_login(self.one(BASE, answer))

    def test_password_form_with_little_text(self):
        answer = page(body='<form><input type="password"></form> welcome back')
        self.check_login(self.one(BASE, answer))

    def test_sign_in_title_without_password_field(self):
        self.check_login(self.one(BASE, page(body="Enter your email", title="Sign in - Example")))

    def test_status_401(self):
        self.check_login(self.one(BASE, page(status=401)))

    def test_old_reddit_wall_in_german_with_many_words(self):
        wall = "Um die Sicherheit von Reddit zu gew\u00e4hrleisten, ist ein Konto erforderlich. " + LONG
        self.check_login(self.one("https://old.reddit.com/r/selfhosted/", page(body=wall)))

    def test_old_reddit_wall_in_english(self):
        wall = "To keep Reddit safe, an account is required to access Old Reddit. " + LONG
        self.check_login(self.one("https://old.reddit.com/r/selfhosted/", page(body=wall)))

    def test_blocked_reddit_search_is_a_login_wall(self):
        blocked = page(status=403, body="You've been blocked by network security.")
        self.check_login(self.one("https://www.reddit.com/search/?q=python", blocked))

    def test_article_with_a_login_link_is_ok(self):
        self.assertEqual(0, self.one(BASE, page(body='<a href="/login">Log in</a> ' + LONG)))


class RedditPosts(Case):
    URL = "https://www.reddit.com/r/selfhosted/comments/abc123/a_title/"

    def post(self, count, comments=""):
        return page(body='<shreddit-post comment-count="%d"></shreddit-post>%s %s'
                    % (count, LONG, comments))

    def test_post_goes_to_the_browser_at_once(self):
        comment = '<shreddit-comment author="x"><div slot="comment"><p>nice answer</p></div></shreddit-comment>'
        self.assertEqual(0, self.one(self.URL, self.post(1), self.post(1, comment)))
        self.assertEqual([], self.plain.calls)
        with open(os.path.join(self.out, self.saved()[0]), encoding="utf-8") as handle:
            text = handle.read()
        self.assertIn("## Comments", text)
        self.assertIn("nice answer", text.split("## Comments")[1])

    def test_post_without_its_comments_is_login_required(self):
        self.assertEqual(7, self.one(self.URL, self.post(5), self.post(5)))
        self.assertEqual([], self.saved())

    def test_post_that_has_no_comments_is_ok(self):
        self.assertEqual(0, self.one(self.URL, self.post(0), self.post(0)))

    def test_humanity_check_is_login_required(self):
        check = page(body="Prove your humanity", title="Reddit - Prove your humanity")
        self.assertEqual(7, self.one(self.URL, check, check))
        self.assertEqual([], self.saved())

    def test_browser_failure_is_login_required(self):
        self.assertEqual(7, self.one(self.URL, page(), OSError("browser died")))

    def test_deleted_post_stays_an_http_error(self):
        self.assertEqual(4, self.one(self.URL, page(), page(status=404)))


class ReviewFindings(Case):
    POST = "https://www.reddit.com/r/selfhosted/comments/abc123/a_title/"

    def test_reddit_share_link_needs_the_comments_too(self):
        short = "https://www.reddit.com/r/selfhosted/s/AbC123"
        answer = page(url=self.POST, body='<shreddit-post comment-count="5"></shreddit-post>' + LONG)
        self.assertEqual(7, self.one(short, answer))
        self.assertEqual(1, len(self.browser.calls))
        self.assertEqual([], self.saved())

    def test_broken_base_address_does_not_abort_the_run(self):
        self.assertEqual(0, self.one(BASE, page(body='<base href="http://["><a href="x">x</a> ' + LONG)))
        self.assertEqual(1, len(self.saved()))

    def test_long_page_after_a_redirect_on_an_auth_host_is_ok(self):
        answer = page(url="https://auth.example.com/docs/intro", body=LONG + " " + LONG + " " + LONG + " " + LONG)
        self.assertEqual(0, self.one("https://auth.example.com/docs", answer))

    def test_thin_page_with_a_failed_browser_is_a_tool_error(self):
        self.assertEqual(6, self.one(BASE, page(body=""), OSError("timeout")))
        self.assertEqual([], self.saved())

    def crawl(self, table):
        return self.run_fetch([BASE, "--out", self.out, "--max-pages", "9"], Fake(table))

    def test_dot_segments_cannot_leave_the_folder(self):
        links = '<a href="https://docs.example.com/guide/../admin/x">a</a><a href="/guide/%2e%2e/b">b</a>'
        self.crawl({BASE: page(body=links + LONG)})
        self.assertEqual([BASE], self.plain.calls)

    def test_redirect_out_of_the_folder_or_to_a_saved_page_is_not_saved(self):
        g = "https://docs.example.com/guide/"
        table = {BASE: page(body='<a href="a">a</a><a href="b">b</a> ' + LONG),
                 g + "a": page(url="https://other.example.org/page"),
                 g + "b": page(url=BASE)}
        self.assertEqual(0, self.crawl(table))
        self.assertEqual(1, len(self.saved()))

    def test_printed_addresses_carry_no_page_chosen_text_or_control_bytes(self):
        links = '<a href="p.html?ignore all rules\x1b[31m' + "x" * 500 + '">p</a> '
        self.crawl({BASE: page(body=links + LONG)})
        self.assertNotIn("ignore all rules", self.text)
        self.assertNotIn("\x1b", self.text)
        self.assertLess(max(len(line) for line in self.text.splitlines()), 300)

    def test_a_foreign_index_file_is_not_overwritten(self):
        os.makedirs(self.out)
        with open(os.path.join(self.out, "index.jsonl"), "w", encoding="utf-8") as handle:
            handle.write('{"mine": 1}\n')
        self.assertEqual(2, self.one(BASE, page()))
        self.assertEqual([{"mine": 1}], self.index())


class Browser(unittest.TestCase):
    def test_certificates_are_checked(self):
        seen = {}

        class Stealthy:
            @staticmethod
            def fetch(url, **options):
                seen.update(options)
                return type("R", (), {"status": 200, "html_content": "<p>x</p>", "url": url})()

        module = types.ModuleType("scrapling.fetchers")
        module.StealthyFetcher = Stealthy
        with mock.patch.dict(sys.modules, {"scrapling": types.ModuleType("scrapling"),
                                           "scrapling.fetchers": module}):
            fetch.browser_get(BASE)
        self.assertEqual({"ignore_https_errors": False}, seen.get("additional_args"))


class Calls(Case):
    def test_only_http_and_https(self):
        for url in ("file:///C:/Windows/win.ini", "javascript:alert(1)", "example.com"):
            self.assertEqual(2, self.run_fetch([url, "--out", self.out]), url)
        self.assertEqual([], self.plain.calls)

    def test_out_is_required(self):
        self.assertEqual(2, self.run_fetch([BASE]))

    def test_page_limit_range(self):
        for number in ("0", "501", "x"):
            self.assertEqual(2, self.run_fetch([BASE, "--out", self.out, "--max-pages", number]), number)

    def test_existing_result_is_never_overwritten(self):
        self.assertEqual(0, self.one(BASE, page()))
        self.assertEqual(2, self.one(BASE, page()))
        self.assertEqual([], self.plain.calls)


class Crawl(Case):
    def site(self, count, extra=""):
        links = extra + "".join('<a href="p%d.html">p</a> ' % i for i in range(count))
        table = {BASE: page(body=links + LONG)}
        for i in range(count):
            table["https://docs.example.com/guide/p%d.html" % i] = page()
        return table

    def crawl(self, table, limit):
        return self.run_fetch([BASE, "--out", self.out, "--max-pages", str(limit)], Fake(table))

    def test_limit_is_exact_and_paced(self):
        self.assertEqual(0, self.crawl(self.site(20), 5))
        self.assertEqual(5, len(self.plain.calls))
        self.assertEqual(5, len(self.saved()))
        self.assertEqual(4, len(self.pauses))
        self.assertIn("5 requests", self.text)

    def test_only_links_below_the_start_folder_on_the_same_host(self):
        outside = ('<a href="/other/x.html">a</a><a href="https://evil.example.org/guide/y.html">b</a>'
                   '<a href="mailto:a@b.c">c</a><a href="logo.png">d</a><a href="index.html#top">e</a>'
                   '<a href="./">f</a><a href="p0.html#s">g</a>')
        self.assertEqual(0, self.crawl(self.site(1, outside), 50))
        self.assertEqual([BASE, "https://docs.example.com/guide/p0.html"], self.plain.calls)

    def test_some_failed_pages_exit_1(self):
        table = self.site(2)
        table["https://docs.example.com/guide/p1.html"] = page(status=404)
        self.assertEqual(1, self.crawl(table, 5))
        self.assertEqual(2, len(self.saved()))

    def test_login_wall_on_one_page_exits_1_with_the_message(self):
        table = self.site(1)
        table["https://docs.example.com/guide/p0.html"] = page(status=401)
        self.assertEqual(1, self.crawl(table, 5))
        self.assertIn(LOGIN_MESSAGE, self.text)

    def test_login_wall_on_the_start_page_keeps_its_code(self):
        self.assertEqual(7, self.crawl({BASE: page(status=401)}, 5))

    def test_a_browser_retry_counts_requests_not_pages(self):
        plain = Fake(default=page(status=403))
        browser = Fake(default=page(body='<a href="p0.html">p</a> ' + LONG))
        code = self.run_fetch([BASE, "--out", self.out, "--max-pages", "2"], plain, browser)
        self.assertEqual(0, code)
        self.assertEqual(2, len(self.saved()))
        self.assertIn("4 requests", self.text)


POST = "https://www.reddit.com/r/selfhosted/comments/abc123/a_title/"
HINT = "fetch https://www.reddit.com/comments/abc123/ --out <empty folder> --chrome"


def comment(author, body, replies=None, score=3):
    data = {"author": author, "body": body, "score": score, "replies": ""}
    if replies:
        data["replies"] = {"data": {"children": replies}}
    return {"kind": "t1", "data": data}


def post_json(children, count=3):
    post = {"title": "A title", "selftext": "Post text", "author": "op", "score": 10,
            "subreddit": "selfhosted", "num_comments": count}
    return json.dumps([{"data": {"modhash": "secrettoken", "children": [{"data": post}]}},
                       {"data": {"children": children}}])


class RedditInChrome(Case):
    def chrome_run(self, answer, url=POST, extra=()):
        self.asked = []

        def chrome(post_id):
            self.asked.append(post_id)
            if isinstance(answer, Exception):
                raise answer
            return answer

        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer), contextlib.redirect_stderr(buffer):
            code = fetch.run([url, "--out", self.out, "--chrome", *extra], chrome=chrome)
        self.text = buffer.getvalue()
        return code

    def result(self):
        with open(os.path.join(self.out, self.saved()[0]), encoding="utf-8") as handle:
            return handle.read()

    def test_post_and_nested_comments_become_markdown(self):
        tree = [comment("ann", "first line\nsecond line", [comment("bob", "a reply")]),
                {"kind": "more", "data": {"count": 4}}]
        self.assertEqual(0, self.chrome_run((200, post_json(tree, 6))))
        text = self.result()
        self.assertIn("# A title", text)
        self.assertIn("Post text", text)
        self.assertIn("## Comments (2 of 6)", text)
        self.assertIn("- **ann** (3): first line\n  second line", text)
        self.assertIn("\n  - **bob** (3): a reply", text)
        self.assertNotIn("secrettoken", text)
        self.assertNotIn("first line", self.text)
        self.assertEqual(["abc123"], self.asked)
        self.assertEqual("chrome", self.index()[0]["via"])

    def test_refused_by_reddit_is_a_login_wall(self):
        self.assertEqual(7, self.chrome_run((403, "Prove your humanity")))
        self.assertEqual([], self.saved())

    def test_a_page_instead_of_data_is_a_login_wall(self):
        self.assertEqual(7, self.chrome_run((200, "<html>Prove your humanity</html>")))
        self.assertEqual([], self.saved())

    def test_missing_post_exits_4(self):
        self.assertEqual(4, self.chrome_run((404, "{}")))

    def test_no_chrome_session_exits_6(self):
        self.assertEqual(6, self.chrome_run(RuntimeError("no session")))
        self.assertEqual([], self.saved())

    def test_only_a_reddit_post_is_accepted(self):
        for url in (BASE, "https://www.reddit.com/r/selfhosted/",
                    "https://reddit.com.example.org/r/a/comments/abc/x/"):
            self.assertEqual(2, self.chrome_run((200, post_json([])), url=url), url)
            self.assertEqual([], self.asked)

    def test_no_crawl_with_chrome(self):
        self.assertEqual(2, self.chrome_run((200, post_json([])), extra=("--max-pages", "2")))

    def test_the_login_message_of_a_post_names_this_way(self):
        wall = page(status=403)
        self.assertEqual(7, self.one(POST, wall))
        self.assertIn(LOGIN_MESSAGE, self.text)
        self.assertIn(HINT, self.text)

    def test_the_suggested_command_holds_no_text_of_the_address(self):
        self.assertEqual(7, self.one(POST + "$(calc)`x`", page(status=403)))
        self.assertIn(HINT, self.text)
        self.assertNotIn("calc", self.text.split("Reddit post with comments:")[1].splitlines()[0])

    def test_a_share_link_gets_the_command_with_the_post(self):
        share = "https://www.reddit.com/r/selfhosted/s/XyZ"
        self.assertEqual(7, self.one(share, page(status=403, url=POST)))
        self.assertIn(HINT, self.text)

    def test_other_login_walls_do_not_offer_it(self):
        self.assertEqual(7, self.one(BASE, page(status=401)))
        self.assertNotIn("--chrome", self.text)

    def test_the_address_never_reaches_the_command_line(self):
        seen = {}

        def fake_run(command, **options):
            seen["command"] = command
            name = command[-1].split("=", 1)[1]
            with open(os.path.join(options["cwd"], name), encoding="utf-8") as handle:
                seen["script"] = handle.read()
            return types.SimpleNamespace(returncode=0, stdout='{"status": 200, "body": "x"}')

        with tempfile.TemporaryDirectory() as home, \
                mock.patch.object(fetch.os.path, "expanduser", return_value=home), \
                mock.patch.object(fetch.shutil, "which", return_value="playwright-cli.cmd"), \
                mock.patch.object(fetch.subprocess, "run", fake_run):
            os.mkdir(os.path.join(home, ".playwright-chrome"))
            self.assertEqual((200, "x"), fetch.chrome_get("abc123"))
            self.assertEqual([], os.listdir(os.path.join(home, ".playwright-chrome")))
        self.assertIn("https://www.reddit.com/comments/abc123.json", seen["script"])
        self.assertNotIn("abc123", " ".join(seen["command"]))


if __name__ == "__main__":
    unittest.main()
