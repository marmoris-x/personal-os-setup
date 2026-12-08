"""fetch - turn a web address into markdown files.

    fetch <url> --out <folder> [--max-pages N] [--browser]
    fetch <reddit post> --out <folder> --chrome

--chrome reads one Reddit post with its comments through the owner's logged-in Chrome
(playwright-cli session "chrome", skill browser): a temporary tab asks Reddit for the post's data.

Scrapling gets the page (plain HTTP first, its stealth browser on a block or too little text),
Trafilatura turns it into markdown, and this script counts the page limit itself. It prints one
line per page and a total, never page text.

Exit codes: 0 all pages ok; 1 crawl with some failed pages; 2 wrong call; 3 block page;
4 HTTP error; 5 under 80 words (file saved, marked thin); 6 network, timeout or tool error;
7 login wall. Block pages, login walls and HTTP errors are never saved.

Runs in its own environment, ~/.local/share/fetch (venv and browsers); the starters
fetch, fetch.cmd and fetch.ps1 call it. The two libraries are imported only when a page is really
fetched, so the tests run with the standard library alone.
"""

import argparse
import json
import logging
import os
import posixpath
import re
import shutil
import subprocess
import sys
import tempfile
import time
import warnings
from collections import namedtuple
from html.parser import HTMLParser
from urllib.parse import urldefrag, urljoin, urlsplit, urlunsplit

# status is None when no answer came; requests is how many page requests the fetcher sent
Page = namedtuple("Page", "status html url content_type requests")
Result = namedtuple("Result", "url verdict status words via text final_url links requests note")

MAX_PAGES = 500
MIN_WORDS = 80
LOGIN_MESSAGE = "login required - use playwright-cli with my logged-in Chrome"
EXIT = {"ok": 0, "blocked": 3, "http": 4, "thin": 5, "error": 6, "login": 7}
SAVED = ("ok", "thin")

BLOCK_TITLES = ("just a moment", "attention required", "access denied", "403 forbidden",
                "prove your humanity", "are you a robot")
BLOCK_MARKERS = ("403 forbidden", "access denied", "verify you are human",
                 "verifying you are human", "verify you are a human",
                 "enable javascript and cookies", "you have been blocked", "you've been blocked",
                 "checking your browser", "are you a robot", "blocked by network security",
                 "prove your humanity")
LOGIN_PHRASES = ("account is required to access", "ist ein konto erforderlich",
                 "log in to continue", "sign in to continue", "login to continue",
                 "you must be logged in", "you need to be logged in", "please log in to",
                 "please sign in to", "melde dich an, um", "bitte melde dich an",
                 "bitte melden sie sich an", "anmelden, um fortzufahren")
LOGIN_PATH = re.compile(r"/(login|log-in|signin|sign-in|sign_in|sign_up|authwall|anmelden)"
                        r"(\.\w+)?(/|$)|/ap/signin", re.I)
LOGIN_HOST = re.compile(r"^(login|signin|accounts|auth|sso)\.", re.I)
LOGIN_TITLE = re.compile(r"(^\s*|[|\-–·:]\s*)(log ?in|sign ?in|anmelden|einloggen|"
                         r"melde dich an)\b", re.I)
SKIP_LINKS = re.compile(r"\.(pdf|zip|gz|tgz|bz2|xz|7z|png|jpe?g|gif|svg|webp|ico|mp[34]|webm|avi|"
                        r"mov|exe|msi|dmg|whl|css|js|json|xml|woff2?|ttf|epub)$", re.I)


# ---- reading the HTML (standard library) -----------------------------------------------------
class _Html(HTMLParser):
    """Title, visible text, links, password field and Reddit's comment elements."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.title, self.text, self.links = [], [], []
        self.password = False
        self.comment_count = None
        self.comments = []  # [author, [text parts]]
        self._skip = 0
        self._in_title = False
        self._author = ""
        self._body = 0  # depth of <div> inside the current comment body

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag in ("script", "style", "noscript", "template"):
            self._skip += 1
        elif tag == "title":
            self._in_title = True
        elif tag in ("a", "base") and attrs.get("href"):
            self.links.append((tag, attrs["href"]))
        elif tag == "input" and (attrs.get("type") or "").lower() == "password":
            self.password = True
        elif tag == "shreddit-post" and (attrs.get("comment-count") or "").isdigit():
            self.comment_count = int(attrs["comment-count"])
        elif tag == "shreddit-comment":
            self._author = attrs.get("author") or ""
        if tag == "div":
            if self._body:
                self._body += 1
            elif attrs.get("slot") == "comment":
                self._body = 1
                self.comments.append([self._author, []])

    def handle_endtag(self, tag):
        if tag in ("script", "style", "noscript", "template"):
            self._skip = max(0, self._skip - 1)
        elif tag == "title":
            self._in_title = False
        elif tag == "div" and self._body:
            self._body -= 1

    def handle_data(self, data):
        if self._skip:
            return
        if self._in_title:
            self.title.append(data)
            return
        self.text.append(data)
        if self._body:
            self.comments[-1][1].append(data)


def read_html(html):
    parser = _Html()
    parser.feed(html or "")
    parser.close()
    return parser


def count_words(markdown):
    plain = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", markdown)
    return len(re.findall(r"\w[\w'’-]*", plain))


# ---- judging a page --------------------------------------------------------------------------
def is_reddit(url):
    host = (urlsplit(url).hostname or "").lower()
    return host in ("reddit.com", "redd.it") or host.endswith(".reddit.com")


def is_reddit_post(url):
    return is_reddit(url) and bool(re.match(r"^(/r/[^/]+)?/comments/\w+", urlsplit(url).path))


def _place(url):
    parts = urlsplit(url)
    host = (parts.hostname or "").lower()
    return (host[4:] if host.startswith("www.") else host), parts.path.rstrip("/")


def is_login(url, final_url, status, words, markdown, doc):
    if status == 401:
        return True
    if status >= 400 and status != 403:
        return False
    host, path = _place(final_url)
    old_host, old_path = _place(url)
    if words < 600 and (old_host, old_path) != (host, path) and (
            LOGIN_PATH.search(path) or (old_host != host and LOGIN_HOST.search(host))):
        return True
    head = " ".join((markdown or " ".join(doc.text)).split())[:700].lower()
    if words < 600 and any(phrase in head for phrase in LOGIN_PHRASES):
        return True
    if doc.password and (words < 150 or (words < 400 and LOGIN_PATH.search(path))):
        return True
    return words < 150 and bool(LOGIN_TITLE.search(" ".join(doc.title)))


def is_blocked(status, words, markdown, doc):
    if status in (403, 429):
        return True
    title = " ".join(doc.title).lower()
    if words < 400 and any(marker in title for marker in BLOCK_TITLES):
        return True
    # a long article may quote a marker, so the text only counts when the page is short
    text = markdown.lower()
    if words < MIN_WORDS:
        text += " " + " ".join(" ".join(doc.text).split()).lower()
    return words < 400 and any(marker in text for marker in BLOCK_MARKERS)


def judge(url, page, extract):
    """(verdict, words, markdown, parsed html, note) for one answer."""
    empty = read_html("")
    if page.status is None:
        return "error", 0, "", empty, "no answer"
    kind = (page.content_type or "").split(";")[0].strip().lower()
    final_url = page.url or url
    if kind in ("text/plain", "text/markdown", "text/x-markdown"):
        doc, markdown = empty, page.html
    elif not kind or "html" in kind or "xml" in kind:
        doc = read_html(page.html)
        markdown = (extract(page.html, final_url) or "") if page.html else ""
    else:
        if page.status >= 400:
            return "http", 0, "", empty, ""
        return "error", 0, "", empty, "not a web page: " + kind
    words = count_words(markdown)
    if is_login(url, final_url, page.status, words, markdown, doc):
        verdict = "login"
    elif is_blocked(page.status, words, markdown, doc):
        # a blocked Reddit page (search above all) opens only in a logged-in browser
        verdict = "login" if is_reddit(url) else "blocked"
    elif page.status >= 400:
        verdict = "http"
    else:
        verdict = "thin" if words < MIN_WORDS else "ok"
    return verdict, words, markdown, doc, ""


def _attempt(url, fetcher, via, extract):
    """(Result, parsed html); the html is None when the fetcher failed."""
    try:
        page = fetcher(url)
        verdict, words, markdown, doc, note = judge(url, page, extract)
    except Exception as exc:  # any library or browser failure is one failed page, not a crash
        message = (str(exc).strip().splitlines() or [""])[0][:200]
        return Result(url, "error", None, 0, via, "", url, [], 1,
                      "%s: %s" % (type(exc).__name__, message)), None
    final_url = page.url or url
    links = []
    base = next((href for tag, href in doc.links if tag == "base"), None)
    try:
        root = urljoin(final_url, base) if base else final_url
    except ValueError:
        root = final_url
    for tag, href in doc.links:
        if tag == "a":
            try:
                links.append(urljoin(root, href.strip()))
            except ValueError:
                continue
    return Result(url, verdict, page.status, words, via, markdown, final_url, links,
                  page.requests, note), doc


def _with_comments(result, doc):
    """A Reddit post counts only with its comments; otherwise it needs the logged-in browser."""
    if result.verdict == "http":
        return result
    comments = []
    if doc is not None:
        for author, parts in doc.comments:
            text = " ".join(" ".join(parts).split())
            if text:
                comments.append("- **%s:** %s" % (author or "?", text))
    missing = not comments and (doc is None or doc.comment_count != 0)
    if result.verdict not in SAVED or missing:
        return result._replace(verdict="login", note=result.note or "no comments")
    if comments:
        text = result.text.rstrip() + "\n\n## Comments\n\n" + "\n".join(comments) + "\n"
        return result._replace(text=text, words=count_words(text), verdict="ok")
    return result


def fetch_page(url, plain, browser, extract, force_browser=False):
    post = is_reddit_post(url)
    first = None
    if not (force_browser or post):
        first = _attempt(url, plain, "plain", extract)[0]
        post = is_reddit_post(first.final_url)  # a share link only shows its post after redirect
        retry = (post and first.verdict != "http") or first.verdict in ("blocked", "thin") or (
            first.verdict == "login" and is_reddit(url))
        if not retry:
            return first
    second, doc = _attempt(url, browser, "browser", extract)
    if post or is_reddit_post(second.final_url):
        return _with_comments(second, doc)
    if first is None:
        return second
    requests = first.requests + second.requests
    if second.verdict == "error" and first.verdict != "thin":
        return first._replace(requests=requests, note="browser failed: " + second.note)
    return second._replace(requests=requests)


# ---- a Reddit post through the logged-in Chrome ----------------------------------------------
def reddit_post_id(url):
    """The post's id in ASCII letters and digits, or None when this is no Reddit post."""
    found = is_reddit(url) and re.match(r"^(?:/r/[^/]+)?/comments/(\w+)", urlsplit(url).path,
                                        re.ASCII)
    return found.group(1) if found else None


def reddit_markdown(data):
    """The post and its comment tree. Only these fields: the answer also holds session tokens."""
    post = data[0]["data"]["children"][0]["data"]
    lines, shown_count = [], 0

    def walk(children, depth):
        nonlocal shown_count
        for child in children:
            if child.get("kind") != "t1":
                continue
            item = child["data"]
            shown_count += 1
            pad = "  " * depth
            body = (item.get("body") or "").strip().splitlines() or [""]
            lines.append("%s- **%s** (%s): %s" % (pad, item.get("author"), item.get("score"),
                                                  body[0]))
            lines.extend((pad + "  " + line).rstrip() for line in body[1:])
            if item.get("replies"):
                walk(item["replies"]["data"]["children"], depth + 1)

    walk(data[1]["data"]["children"], 0)
    head = ["# " + post["title"], "",
            "r/%s, by %s, %s points" % (post.get("subreddit"), post.get("author"),
                                        post.get("score"))]
    for text in (post.get("url_overridden_by_dest"), (post.get("selftext") or "").strip()):
        if text:
            head += ["", text]
    head += ["", "## Comments (%d of %s)" % (shown_count, post.get("num_comments")), ""]
    return "\n".join(head + lines) + "\n"


def chrome_get(post_id):
    """(status, body) of the post's data, read in a temporary tab of the open Chrome session."""
    folder = os.path.join(os.path.expanduser("~"), ".playwright-chrome")
    program = shutil.which("playwright-cli")
    if not program or not os.path.isdir(folder):
        raise RuntimeError("playwright-cli or its folder ~/.playwright-chrome is missing")
    address = "https://www.reddit.com/comments/%s.json?limit=500&raw_json=1" % post_id
    code = ("async page => { const tab = await page.context().newPage(); try { "
            "const answer = await tab.goto(%s); "
            "return { status: answer.status(), body: await answer.text() }; "
            "} finally { await tab.close(); } }\n" % json.dumps(address))
    # the address travels inside the file: playwright-cli is a .cmd file on Windows
    handle, path = tempfile.mkstemp(prefix="fetch-", suffix=".js", dir=folder)
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as script:
            script.write(code)
        done = subprocess.run([program, "--raw", "-s=chrome", "run-code",
                               "--filename=" + os.path.basename(path)],
                              cwd=folder, capture_output=True, encoding="utf-8",
                              errors="replace", timeout=90)
    finally:
        os.remove(path)
    try:
        answer = json.loads(done.stdout)
        return answer["status"], answer["body"]
    except (ValueError, KeyError, TypeError):
        raise RuntimeError("no answer from Chrome - attach first: "
                           "playwright-cli attach --cdp=chrome (skill browser)")


def chrome_page(url, chrome):
    """The Result for one Reddit post read with --chrome."""
    def result(verdict, status, text="", note=""):
        return Result(url, verdict, status, count_words(text), "chrome", text, url, [], 1, note)

    try:
        status, body = chrome(reddit_post_id(url))
        if status in (401, 403, 429):
            return result("login", status, note="Reddit refused: open reddit.com in Chrome, log in")
        if status >= 400:
            return result("http", status)
        try:
            data = json.loads(body)
        except ValueError:
            return result("login", status, note="Reddit sent a page instead of data")
        return result("ok", status, reddit_markdown(data))
    except Exception as exc:  # no session, a timeout or an unknown answer is one failed page
        message = (str(exc).strip().splitlines() or [""])[0][:200]
        return result("error", None, note="%s: %s" % (type(exc).__name__, message))


# ---- crawl and files -------------------------------------------------------------------------
def link_key(url):
    """The same page under its usual spellings: no fragment, no trailing index.html or slash."""
    parts = urlsplit(urldefrag(url)[0])
    path = re.sub(r"/index\.html?$", "/", parts.path).rstrip("/")
    return urlunsplit(("", (parts.netloc or "").lower(), path, parts.query, ""))


def tidy(link):
    """The link without fragment and without . or .. segments (also written as %2e)."""
    parts = urlsplit(urldefrag(link)[0])
    path = re.sub(r"%2e", ".", parts.path, flags=re.I)
    if re.search(r"/\.\.?(/|$)", path):
        end = "/" if re.search(r"/\.{0,2}$", path) else ""
        path = posixpath.normpath(path).rstrip("/") + end or "/"
    else:
        path = parts.path
    return urlunsplit((parts.scheme, parts.netloc, path, parts.query, ""))


def shown(text, limit=200):
    """Page-chosen text on one printed line: no control or format bytes, bounded length."""
    text = "".join(c if c.isprintable() else "?" for c in text)
    return text if len(text) <= limit else text[:limit] + "..."


def shown_url(url):
    base, mark, query = url.partition("?")
    if not re.fullmatch(r"[\w=&.%+/:-]{0,80}", query):
        query = "..."
    return shown(re.sub(r"\s", "%20", base) + mark + query)


def wanted(link, host, folder):
    parts = urlsplit(link)
    return (parts.scheme in ("http", "https") and parts.netloc.lower() == host
            and parts.path.startswith(folder) and not SKIP_LINKS.search(parts.path))


def file_name(number, url):
    path = re.sub(r"\.(html?|php|aspx?|md|txt)$", "", urlsplit(url).path.rstrip("/"))
    slug = re.sub(r"[^a-z0-9]+", "-", path.lower()).strip("-")[-60:].strip("-")
    if not slug:
        slug = re.sub(r"[^a-z0-9]+", "-", (urlsplit(url).hostname or "page").lower()).strip("-")
    return "%03d-%s.md" % (number, slug[:60])


def _address(value):
    parts = urlsplit(value)
    if parts.scheme not in ("http", "https") or not parts.hostname or re.search(r"\s", value):
        raise argparse.ArgumentTypeError("only http and https addresses: %r" % value)
    return value


def _limit(value):
    if not value.isdigit() or not 1 <= int(value) <= MAX_PAGES:
        raise argparse.ArgumentTypeError("--max-pages takes 1 to %d" % MAX_PAGES)
    return int(value)


def _arguments(argv):
    parser = argparse.ArgumentParser(prog="fetch", allow_abbrev=False,
                                     description="Turn a web address into markdown files.")
    parser.add_argument("url", type=_address)
    parser.add_argument("--out", required=True, help="folder for the markdown files")
    parser.add_argument("--max-pages", type=_limit,
                        help="also follow links below the start address's folder (1-500)")
    parser.add_argument("--browser", action="store_true", help="use the browser at once")
    parser.add_argument("--chrome", action="store_true",
                        help="one Reddit post with comments, through the logged-in Chrome")
    args = parser.parse_args(argv)
    if args.chrome and (args.max_pages or args.browser or not is_reddit_post(args.url)):
        parser.error("--chrome takes one Reddit post address, without --max-pages or --browser")
    if os.path.isfile(args.out):
        parser.error("--out is a file: " + args.out)
    if os.path.isdir(args.out) and any(re.match(r"\d{3}-.*\.md$", f) for f in os.listdir(args.out)):
        parser.error("--out already holds a result, choose an empty folder: " + args.out)
    index = os.path.join(args.out, "index.jsonl")
    if os.path.isfile(index) and not _own_index(index):
        parser.error("--out already holds another index.jsonl: " + args.out)
    return args


def _own_index(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return all("verdict" in json.loads(line) for line in handle if line.strip())
    except (OSError, ValueError, TypeError):
        return False


def run(argv, plain=None, browser=None, extract=None, sleep=time.sleep, chrome=None):
    try:
        args = _arguments(argv)
    except SystemExit as exc:
        return 0 if exc.code == 0 else 2
    plain, browser, extract = plain or plain_get, browser or browser_get, extract or to_markdown
    try:
        os.makedirs(args.out, exist_ok=True)
        index = open(os.path.join(args.out, "index.jsonl"), "w", encoding="utf-8", newline="\n")
    except OSError as exc:
        print("cannot write to --out: %s" % exc)
        return 6

    limit = args.max_pages or 1
    start = urlsplit(args.url)
    host, folder = start.netloc.lower(), None
    queue, known, stored = [args.url], {link_key(args.url)}, set()
    verdicts, saved, requests, asked = [], 0, 0, 0
    with index:
        while queue and asked < limit:
            url = queue.pop(0)
            if asked:
                sleep(1)
            asked += 1  # counted before the first request
            if args.chrome:
                result = chrome_page(url, chrome or chrome_get)
            else:
                result = fetch_page(url, plain, browser, extract, args.browser)
            requests += result.requests
            if args.max_pages and folder is not None and result.verdict in SAVED:
                # a followed link may redirect: out of the folder, or to a page already saved
                if not wanted(result.final_url, host, folder):
                    result = result._replace(verdict="outside", links=[])
                elif link_key(result.final_url) in stored:
                    result = result._replace(verdict="again", links=[])
            verdicts.append(result.verdict)
            name = None
            if result.verdict in SAVED:
                saved += 1
                name = file_name(saved, result.final_url)
                stored.add(link_key(result.final_url))
                text = result.text
                if result.verdict == "thin":
                    text = "<!-- fetch: thin, %d words -->\n\n%s" % (result.words, text)
                with open(os.path.join(args.out, name), "w", encoding="utf-8", newline="\n") as out:
                    out.write(text)
            index.write(json.dumps({"url": url, "final_url": result.final_url,
                                    "status": result.status, "verdict": result.verdict,
                                    "words": result.words, "via": result.via, "file": name},
                                   ensure_ascii=False) + "\n")
            index.flush()
            print("%-8s %3s %6d words  %-7s %s%s" % (
                result.verdict, result.status or "-", result.words, result.via, shown_url(url),
                "  (%s)" % shown(result.note, 120) if result.note else ""))
            if result.verdict == "login":
                print(LOGIN_MESSAGE)
                # a share link only shows its post after the redirect; the printed command is
                # built from the post id alone, so no text of an address can end up in a shell
                found = reddit_post_id(url) or reddit_post_id(result.final_url)
                if found and not args.chrome:
                    print("Reddit post with comments: fetch https://www.reddit.com/comments/%s/"
                          " --out <empty folder> --chrome" % found)

            if not args.max_pages:
                continue
            known.add(link_key(result.final_url))
            if folder is None:
                final = urlsplit(result.final_url)
                if final.netloc.lower() != host:
                    print("note: the start address redirects to another host, links there are "
                          "not followed: " + shown_url(result.final_url))
                    final = start
                folder = final.path[:final.path.rfind("/") + 1] or "/"
            if result.verdict in SAVED:
                for link in result.links:
                    try:
                        link = tidy(link)
                    except ValueError:
                        continue
                    if wanted(link, host, folder) and link_key(link) not in known:
                        known.add(link_key(link))
                        queue.append(link)

    verdicts_ok = ("ok", "outside", "again")  # skipped redirects are not failures
    failed = [v for v in verdicts if v not in verdicts_ok]
    if not failed:
        code = 0
    elif len(failed) == len(verdicts) and len(set(failed)) == 1:
        code = EXIT[failed[0]]
    else:
        code = 1
    print("total: %d pages, %d saved, %d not ok, %d requests, exit %d"
          % (len(verdicts), saved, len(failed), requests, code))
    return code


# ---- the real fetchers and the extractor -----------------------------------------------------
def decode_body(body, content_type):
    """Bytes to text: the header's charset, else the meta tag's, else UTF-8, else Windows-1252."""
    found = (re.search(r"charset=[\"']?([\w.:-]+)", content_type or "", re.I)
             or re.search(r"<meta[^>]+charset=[\"']?([\w.:-]+)",
                          body[:4096].decode("ascii", "replace"), re.I))
    name = found.group(1) if found else "utf-8"
    if name.lower() in ("iso-8859-1", "latin-1", "latin1", "us-ascii"):
        name = "cp1252"  # what browsers do with these labels
    try:
        return body.decode(name)
    except (LookupError, UnicodeDecodeError):
        pass
    try:
        return body.decode("utf-8")
    except UnicodeDecodeError:
        return body.decode("cp1252", errors="replace")


def plain_get(url):
    from scrapling.fetchers import Fetcher
    response = Fetcher.get(url, timeout=30)
    headers = {k.lower(): v for k, v in dict(response.headers).items()}
    kind = headers.get("content-type", "")
    # not response.html_content: Scrapling 0.5.3 fails there on pages that are not UTF-8
    return Page(response.status, decode_body(response.body, kind), str(response.url), kind, 1)


def browser_get(url):
    from scrapling.fetchers import StealthyFetcher
    statuses, sent = [], []

    def watch(page):
        def on_request(request):
            if request.resource_type == "document" and request.frame == page.main_frame:
                sent.append(request.url)

        def on_response(response):
            if response.request.resource_type == "document" and response.frame == page.main_frame:
                statuses.append(response.status)
        page.on("request", on_request)
        page.on("response", on_response)

    response = StealthyFetcher.fetch(url, headless=True, solve_cloudflare=True, timeout=60000,
                                     wait=2000, page_setup=watch,
                                     # Scrapling's own default accepts any certificate
                                     additional_args={"ignore_https_errors": False})
    # after a solved challenge the library may still report the first answer: take the last one
    status = statuses[-1] if statuses else response.status
    return Page(status, str(response.html_content), str(response.url), "text/html",
                max(1, len(sent)))


BLANK = "fetchblankline7q"  # a plain word: Trafilatura strips unprintable characters


def _mark_block(match):
    """One <pre> block with BLANK on every empty line that has code before and after it."""
    out, waiting, seen, filled = [], [], False, False
    for number, part in enumerate(re.split(r"(<[^>]*>)", match.group(2))):
        if number % 2:  # a tag
            out.append(part)
            continue
        for piece in re.split(r"(\n)", part):
            if piece == "\n":
                if seen and not filled:
                    waiting.append(len(out))
                filled = False
            elif piece.strip():
                for place in waiting:
                    out[place] = BLANK + "\n"
                waiting, seen, filled = [], True, True
            out.append(piece)
    return match.group(1) + "".join(out) + match.group(3)


def to_markdown(html, url):
    import trafilatura
    # Trafilatura drops every empty line, also inside code blocks (measured with 2.4.0)
    html = re.sub(r"(?is)(<pre\b[^>]*>)(.*?)(</pre>)", _mark_block, html)
    text = trafilatura.extract(html, url=url, output_format="markdown", include_links=True,
                               include_tables=True, include_formatting=True) or ""
    return text.replace(BLANK, "")


def main():
    home = os.path.join(os.path.expanduser("~"), ".local", "share", "fetch")
    os.environ["PLAYWRIGHT_BROWSERS_PATH"] = os.path.join(home, "browsers")
    warnings.filterwarnings("ignore")
    logging.disable(logging.CRITICAL)  # the libraries log every request
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    try:
        return run(sys.argv[1:])
    except KeyboardInterrupt:
        return 6
    except Exception as exc:
        print("fetch failed: %s: %s" % (type(exc).__name__, str(exc)[:300]))
        return 6


if __name__ == "__main__":
    sys.exit(main())
