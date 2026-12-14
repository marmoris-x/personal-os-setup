---
name: omnisearch
description: Web research with the local omnisearch CLI (osearch.exe), which asks about a dozen search engines at once, fetches the top pages and archives every run. Use when a question needs current web facts from several sources - versions, docs, bugs, prices, comparisons, community opinions, repositories.
---

# omnisearch

Binary (always use the full path, it is not on PATH):

    {{HOME}}\.local\share\omnisearch\osearch.exe

## Rules

1. **Search in English by default**, even when the user speaks German; use another language when the topic is better covered there. If the owner names languages (also per source), follow exactly that. Answer the user in their language.
2. Never read or print `{{HOME}}\.local\share\omnisearch\keys.env`. The program reads its keys itself.
3. `osearch research` (the engines' own research agents) is costly: without `--approved` it only prints the cost estimate. Ask the user before approving.
4. Start with `osearch runs --find "<topic>"` when the topic may have been researched before.
5. Redirect the output to a file and read it selectively (it is about 18,000 characters per run):
   `& {{HOME}}\.local\share\omnisearch\osearch.exe "query" *> {{DEV}}\Temp\<task>\q1.txt`, then Grep or Read with offset and limit.
6. Pass `--run <run>` to `read` and `grep`: "the last run" is shared between sessions, and parallel agents change it. Always pass it when others may search.

## Commands

| Need | Command |
|---|---|
| Quick research (search, fetch top pages, summary) | `osearch "query"` |
| Several questions in one run | `osearch "q1" "q2"` (prefix `community: q2` sets a mode) |
| One mode / chosen engines | `osearch search -m code -p exa,github --fetch 0 -q "query"` |
| Read pages | `osearch fetch <url>...` |
| Outline / one section of a run | `osearch read p3` / `osearch read p3#4 --run <run>` |
| Search a run's pages | `osearch grep <words> --run <run>` |
| Top posts of a subreddit | `osearch reddit top <subreddit> --period month --limit 50` (needs a saved Reddit login: without it a 403 also pauses Reddit listing lookups for 6 h, so use a normal community search) |
| Refetch a Reddit thread marked INCOMPLETE COPY | `osearch fetch <url> --parent <run> --refetch` |
| Wait for background pages or synthesis | `osearch wait <run>`, started as a background command |
| Whole docs site | `osearch crawl <docs-url>` |
| Past runs | `osearch runs` |
| Keys and tools | `osearch doctor` (`--probe` test-calls every engine, billed) |
| Tools in tested versions | `osearch update` (`--check` only lists the versions) |

Modes: general, news, academic, code, community, forums, social, deep, people, scholar, patents, images, places, shopping.
`search` needs `-q`; the quick form takes the query as a plain argument.
Keenable and TinyFish are engines now (keyed).

## Cost notes

- A normal run takes a few seconds and costs a few cents. Current unit prices: the `unitprice` values in `{{HOME}}\.local\share\omnisearch\config\config.toml`.
- Only `deep` mode switches the parallel engine to its more expensive `advanced` tier.
- Every run is archived under `{{HOME}}\.local\share\omnisearch\data\archive\runs\<run>\` (summary.md, pages, raw answers).

## Gotchas

- `osearch` is not found without the full path.
- `search -p browserless` finds nothing: browserless is a last-resort page reader (`fetch` tier), not a search engine.
- Reddit needs a real query; the doctor's probe once failed with a 404 while a normal community search worked.

Redirect output to a file and read it selectively; for a long page read its outline and one section (`osearch read p3`, `p3#4`). The harness's built-in web search is the last resort.
