# 25. `fetch` replaces Crawl4AI

Date: 2026-12-08

## Status

Accepted by the owner.

## Context

The setup installed Crawl4AI as its local page reader, with a browser folder, a self-test, a repair
script and an install stage of its own. The `fetch` command (Scrapling and Trafilatura) now reads
pages, in one pinned environment with its own browser. Two local page readers meant two browsers
to keep alive.

## Decision

- The `crawl4ai` component, its install stage, checks and helpers are removed.
- The morning run self-tests `fetch` with one page through its browser (`fetch-selftest.ps1`). It
  repairs nothing: it names `install.ps1 -Components fetch-env`.
- Page-reading instructions use `fetch`.

## Consequences

- macOS and Linux have no local page reader any more: `fetch` is set up and tested on Windows only,
  and the owner needs neither system.
- A broken browser stays broken until someone runs the named command.
- A machine that already has Crawl4AI keeps it; the setup does not uninstall it.
