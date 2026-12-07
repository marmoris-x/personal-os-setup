"""Read one page with Crawl4AI: the helper of crawl4ai-selftest.ps1 and crawl4ai-repair.ps1.

Usage:
  <crawl4ai venv python> crawl4ai_check.py <urls.json> <out.jsonl> [--timeout 60]
  <crawl4ai venv python> crawl4ai_check.py --print-browsers-path

Reads the first URL of the JSON array and writes one UTF-8 JSON line:
  {"url": ..., "ok": true, "status": 200}
  {"url": ..., "ok": false, "status": 403, "error": ...}
Exit 0 when the line was written, 2 on a usage error.

The browser folder: Playwright keeps ONE folder (ms-playwright) for every installation on the PC
and deletes a browser version when no client needs it any more
(https://playwright.dev/docs/browsers), so Crawl4AI gets a folder of its own. The setup installs
the browser into the same folder (platform.ps1, Get-PlatformCrawl4AiBrowsersDir).
"""

import argparse
import asyncio
import json
import os
import sys
from pathlib import Path


def browsers_path():
    """Crawl4AI's own browser folder. CRAWL4AI_BROWSERS_PATH replaces it (tests, odd layouts)."""
    override = os.environ.get("CRAWL4AI_BROWSERS_PATH")
    if override:
        return override
    home = Path.home()
    if sys.platform == "win32":
        base = os.environ.get("LOCALAPPDATA") or str(home / "AppData" / "Local")
        return str(Path(base) / "crawl4ai-browsers")
    if sys.platform == "darwin":
        return str(home / "Library" / "Caches" / "crawl4ai-browsers")
    base = os.environ.get("XDG_CACHE_HOME") or str(home / ".cache")
    return str(Path(base) / "crawl4ai-browsers")


async def read_page(url, timeout_s):
    from crawl4ai import AsyncWebCrawler, BrowserConfig, CacheMode, CrawlerRunConfig

    browser_config = BrowserConfig(headless=True, verbose=False, enable_stealth=True)
    run_config = CrawlerRunConfig(cache_mode=CacheMode.BYPASS, verbose=False,
                                  page_timeout=max(1, int(timeout_s * 1000)))
    async with AsyncWebCrawler(config=browser_config) as crawler:
        return await crawler.arun(url=url, config=run_config)


def record_for(url, result):
    status = getattr(result, "status_code", None)
    text = str(getattr(result, "markdown", "") or "")
    if getattr(result, "success", False) and status is not None and status < 400 and text.strip():
        return {"url": url, "ok": True, "status": status}
    error = getattr(result, "error_message", None) or (f"HTTP {status}" if status else "no text")
    return {"url": url, "ok": False, "status": status, "error": error}


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv == ["--print-browsers-path"]:
        print(browsers_path())
        return 0
    parser = argparse.ArgumentParser(description=(__doc__ or "").split("\n\n")[0])
    parser.add_argument("urls")
    parser.add_argument("out")
    parser.add_argument("--timeout", type=float, default=45.0)
    args = parser.parse_args(argv)
    try:
        url = json.loads(Path(args.urls).read_text(encoding="utf-8"))[0]
    except (OSError, ValueError, LookupError, TypeError) as exc:
        print(f"ERROR {type(exc).__name__}: {exc}")
        return 2
    # set for this process only (the browser driver inherits it)
    os.environ["PLAYWRIGHT_BROWSERS_PATH"] = browsers_path()
    os.environ["CRAWL4AI_NO_CLOUD_NOTICE"] = "1"
    try:
        record = record_for(url, asyncio.run(read_page(url, args.timeout)))
    except Exception as exc:  # the browser or the import failed: that is the answer
        record = {"url": url, "ok": False, "status": None, "error": f"{type(exc).__name__}: {exc}"}
    Path(args.out).write_text(json.dumps(record, ensure_ascii=False) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
