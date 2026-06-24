# deploy-checklist

A single Bash script that runs a full post-deployment health checklist across every live site after a Cloudflare Pages or Vercel deploy — HTTP status, response time, `security.txt`, `robots.txt`, and sitemap reachability — then pings IndexNow so search engines pick up the change fast. Built to replace the "open five tabs and squint" routine after every push.

## Setup

```bash
git clone https://github.com/HFawad0231/deploy-checklist.git
cd deploy-checklist
chmod +x check.sh
```

Edit `sites.conf` with your own sites, sitemaps, and IndexNow key. If you want a local override that never gets committed (e.g. with your real IndexNow key), copy it to `sites.local.conf` — `check.sh` prefers that file automatically, and it's git-ignored.

## Usage

```bash
./check.sh                                       # full run: all sites + IndexNow
./check.sh --no-indexnow                         # skip IndexNow submission (useful for testing)
./check.sh --site https://fastflashfiber.com      # check a single site only
./check.sh --quiet                               # suppress per-check progress lines, show summary only
```

Exit code is `0` if every check passed, `1` if anything failed — safe to wire into a CI step right after deploy.

## Sample output

```
╔══════════════════════════════════════╗
║   DEPLOY CHECKLIST — 2026-06-24      ║
╚══════════════════════════════════════╝

Checking Alnoor Escapes (https://alnoorescapes.com)
Checking FastFlashFiber (https://fastflashfiber.com)

SITE                  HTTP   TIME    SECURITY  ROBOTS  SITEMAP
───────────────────────────────────────────────────────────────
Alnoor Escapes        ✓ 200  0.84s   ✓         ✓       ✓
FastFlashFiber        ✓ 200  1.21s   ✓         ✓       ✓

IndexNow submission
  ✓ alnoorescapes.com — SUBMITTED
  ✓ fastflashfiber.com — SUBMITTED

───────────────────────────────────────────────────────────────
5 sites  │  25 checks  │  21 ✓  1 ⚠  3 ✗
IndexNow │  5/5 submitted
Completed in 6.2s
───────────────────────────────────────────────────────────────
```

Colors: green `✓` PASS, yellow `⚠` WARN, red `✗` FAIL.

## What each check does

| Check | Pass condition |
|---|---|
| HTTP status | `200` |
| Response time | `< 2s` (PASS), `2–4s` (WARN), `> 4s` (FAIL) |
| `security.txt` | `GET /.well-known/security.txt` returns `200` |
| `robots.txt` | `GET /robots.txt` returns `200` |
| Sitemap | `GET /sitemap.xml` returns `200` with an XML content-type |

After site checks, each sitemap in `sites.conf` is submitted to the [IndexNow](https://www.indexnow.org) API so Bing/Yandex/etc. re-crawl immediately instead of waiting for the next scheduled crawl.

## Requirements

- Bash 4+ (associative arrays)
- `curl`
- `awk` (for response-time threshold comparisons)

macOS and Linux ship with all of these. On Windows, run it via Git Bash or WSL.

## License

MIT — see [LICENSE](LICENSE).
