#!/usr/bin/env bash
#
# check.sh — post-deployment health checklist.
# Runs HTTP/response-time/security.txt/robots.txt/sitemap checks against every
# site in sites.conf, then pings IndexNow for each sitemap. Meant to be run by
# hand (or from a CI step) right after a Cloudflare Pages / Vercel deploy.
#
# Usage:
#   ./check.sh                    # full run
#   ./check.sh --no-indexnow      # skip IndexNow submission
#   ./check.sh --site <url>       # check a single site only
#   ./check.sh --quiet            # suppress per-check progress lines
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/sites.conf"
[[ -f "${SCRIPT_DIR}/sites.local.conf" ]] && CONFIG_FILE="${SCRIPT_DIR}/sites.local.conf"

CURL_TIMEOUT=10
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT
trap 'echo -e "\033[0;31m✗ FAIL\033[0m — error near line ${LINENO}: ${BASH_COMMAND}" >&2' ERR

NO_INDEXNOW=false
QUIET=false
SINGLE_SITE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-indexnow) NO_INDEXNOW=true; shift ;;
    --site) SINGLE_SITE="${2:-}"; shift 2 ;;
    --quiet) QUIET=true; shift ;;
    *) echo "Unknown flag: $1" >&2; exit 1 ;;
  esac
done

[[ -f "$CONFIG_FILE" ]] || { echo "Missing config: $CONFIG_FILE" >&2; exit 1; }
# shellcheck source=sites.conf
source "$CONFIG_FILE"

# ANSI colors
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
PASS_MARK="${GREEN}✓${NC}"; WARN_MARK="${YELLOW}⚠${NC}"; FAIL_MARK="${RED}✗${NC}"

log() { $QUIET || echo -e "$1"; }

# ---------------------------------------------------------------------------
# Filter to a single site if --site was given
# ---------------------------------------------------------------------------
if [[ -n "$SINGLE_SITE" ]]; then
  FILTERED=()
  for entry in "${SITES[@]}"; do
    [[ "${entry#*|}" == "$SINGLE_SITE" ]] && FILTERED+=("$entry")
  done
  [[ ${#FILTERED[@]} -gt 0 ]] || { echo "No matching site for --site $SINGLE_SITE" >&2; exit 1; }
  SITES=("${FILTERED[@]}")
fi

# ---------------------------------------------------------------------------
# Header
# ---------------------------------------------------------------------------
TODAY="$(date +%Y-%m-%d)"
echo -e "${BOLD}╔══════════════════════════════════════╗${NC}"
printf "${BOLD}║   DEPLOY CHECKLIST — %-15s ║${NC}\n" "$TODAY"
echo -e "${BOLD}╚══════════════════════════════════════╝${NC}"
echo

START_TIME=$(date +%s.%N)

# ---------------------------------------------------------------------------
# Per-check helpers — each prints PASS/WARN/FAIL plus a value, never aborts.
# ---------------------------------------------------------------------------
check_http_status() {
  local url="$1" out_file="$2"
  local code
  code=$(curl -o /dev/null -s -w "%{http_code}" --max-time "$CURL_TIMEOUT" "$url" 2>/dev/null) || true
  [[ -z "$code" ]] && code="000"
  local status="FAIL"
  [[ "$code" == "200" ]] && status="PASS"
  [[ "$code" == "301" || "$code" == "302" ]] && status="WARN"
  echo "${status}|${code}" > "$out_file"
}

check_response_time() {
  local url="$1" out_file="$2"
  local t
  t=$(curl -o /dev/null -s -w "%{time_total}" --max-time "$CURL_TIMEOUT" "$url" 2>/dev/null) || true
  [[ -z "$t" ]] && t="999"
  local status="FAIL"
  awk -v t="$t" 'BEGIN { exit !(t < 2) }' && status="PASS"
  awk -v t="$t" 'BEGIN { exit !(t >= 2 && t <= 4) }' && status="WARN"
  printf "%s|%.2f\n" "$status" "$t" > "$out_file"
}

check_url_200() {
  local url="$1" out_file="$2"
  local code
  code=$(curl -o /dev/null -s -w "%{http_code}" --max-time "$CURL_TIMEOUT" "$url" 2>/dev/null) || true
  [[ -z "$code" ]] && code="000"
  [[ "$code" == "200" ]] && echo "PASS" > "$out_file" || echo "FAIL" > "$out_file"
}

check_sitemap() {
  local url="$1" out_file="$2"
  local headers
  headers=$(curl -s -D - -o /dev/null --max-time "$CURL_TIMEOUT" "$url" 2>/dev/null) || true
  local code
  code=$(echo "$headers" | head -1 | grep -o '[0-9]\{3\}' || true)
  [[ -z "$code" ]] && code="000"
  if [[ "$code" == "200" ]] && echo "$headers" | grep -qi "content-type:.*xml"; then
    echo "PASS" > "$out_file"
  else
    echo "FAIL" > "$out_file"
  fi
}

# ---------------------------------------------------------------------------
# Run all 5 checks per site, in parallel, collecting into arrays
# ---------------------------------------------------------------------------
declare -A HTTP_RESULT TIME_RESULT SEC_RESULT ROBOTS_RESULT SITEMAP_RESULT
SITE_NAMES=()

for entry in "${SITES[@]}"; do
  name="${entry%%|*}"
  url="${entry#*|}"
  SITE_NAMES+=("$name")
  log "${BOLD}Checking ${name}${NC} (${url})"

  f_http="$TMPDIR/${name// /_}.http"
  f_time="$TMPDIR/${name// /_}.time"
  f_sec="$TMPDIR/${name// /_}.sec"
  f_robots="$TMPDIR/${name// /_}.robots"
  f_sitemap="$TMPDIR/${name// /_}.sitemap"

  check_http_status "$url" "$f_http" &
  check_response_time "$url" "$f_time" &
  check_url_200 "${url}/.well-known/security.txt" "$f_sec" &
  check_url_200 "${url}/robots.txt" "$f_robots" &
  check_sitemap "${url}/sitemap.xml" "$f_sitemap" &
  wait

  HTTP_RESULT["$name"]="$(cat "$f_http")"
  TIME_RESULT["$name"]="$(cat "$f_time")"
  SEC_RESULT["$name"]="$(cat "$f_sec")"
  ROBOTS_RESULT["$name"]="$(cat "$f_robots")"
  SITEMAP_RESULT["$name"]="$(cat "$f_sitemap")"
done

# ---------------------------------------------------------------------------
# IndexNow submission
# ---------------------------------------------------------------------------
INDEXNOW_OK=0
INDEXNOW_TOTAL=0

if [[ "$NO_INDEXNOW" == false ]]; then
  echo
  log "${BOLD}IndexNow submission${NC}"
  for sitemap_url in "${SITEMAPS[@]}"; do
    if [[ -n "$SINGLE_SITE" && "$sitemap_url" != "${SINGLE_SITE}"* ]]; then
      continue
    fi
    INDEXNOW_TOTAL=$((INDEXNOW_TOTAL + 1))
    host="$(echo "$sitemap_url" | sed -E 's#https?://([^/]+).*#\1#')"
    body=$(printf '{"host":"%s","key":"%s","urlList":["%s"]}' "$host" "$INDEXNOW_KEY" "$sitemap_url")
    code=$(curl -s -o /dev/null -w "%{http_code}" --max-time "$CURL_TIMEOUT" \
      -X POST "https://api.indexnow.org/indexnow" \
      -H "Content-Type: application/json; charset=utf-8" \
      -d "$body" || echo "000")
    if [[ "$code" == "200" || "$code" == "202" ]]; then
      INDEXNOW_OK=$((INDEXNOW_OK + 1))
      log "  ${PASS_MARK} ${host} — SUBMITTED"
    else
      log "  ${FAIL_MARK} ${host} — FAILED (HTTP ${code})"
    fi
  done
fi

# ---------------------------------------------------------------------------
# Summary table
# ---------------------------------------------------------------------------
echo
printf "%-20s  %-6s %-7s %-9s %-7s %-7s\n" "SITE" "HTTP" "TIME" "SECURITY" "ROBOTS" "SITEMAP"
printf '%s\n' "───────────────────────────────────────────────────────────────"

PASS_COUNT=0; WARN_COUNT=0; FAIL_COUNT=0

# Pure — just returns the glyph for a status, no side effects (safe to call
# via command substitution, which runs in a subshell).
mark_glyph() {
  case "$1" in
    PASS) echo -e "$PASS_MARK" ;;
    WARN) echo -e "$WARN_MARK" ;;
    *)    echo -e "$FAIL_MARK" ;;
  esac
}

# Increments the running totals. Must be called directly (not via $(...)),
# since command substitution would run it in a subshell and the increments
# would be lost when the subshell exits.
count_status() {
  case "$1" in
    PASS) PASS_COUNT=$((PASS_COUNT + 1)) ;;
    WARN) WARN_COUNT=$((WARN_COUNT + 1)) ;;
    *)    FAIL_COUNT=$((FAIL_COUNT + 1)) ;;
  esac
}

for name in "${SITE_NAMES[@]}"; do
  IFS='|' read -r http_status http_code <<< "${HTTP_RESULT[$name]}"
  IFS='|' read -r time_status time_val <<< "${TIME_RESULT[$name]}"
  sec_status="${SEC_RESULT[$name]}"
  robots_status="${ROBOTS_RESULT[$name]}"
  sitemap_status="${SITEMAP_RESULT[$name]}"

  for s in "$http_status" "$time_status" "$sec_status" "$robots_status" "$sitemap_status"; do
    count_status "$s"
  done

  http_field="$(mark_glyph "$http_status") ${http_code}"
  time_field="$(mark_glyph "$time_status") ${time_val}s"
  sec_field="$(mark_glyph "$sec_status")"
  robots_field="$(mark_glyph "$robots_status")"
  sitemap_field="$(mark_glyph "$sitemap_status")"

  printf "%-20s  %-13s %-15s %-9s %-7s %-7s\n" \
    "$name" "$http_field" "$time_field" "$sec_field" "$robots_field" "$sitemap_field"
done

TOTAL_CHECKS=$((PASS_COUNT + WARN_COUNT + FAIL_COUNT))
END_TIME=$(date +%s.%N)
ELAPSED=$(awk -v s="$START_TIME" -v e="$END_TIME" 'BEGIN { printf "%.1f", e - s }')

echo
printf '%s\n' "───────────────────────────────────────────────────────────────"
echo -e "${#SITE_NAMES[@]} sites  │  ${TOTAL_CHECKS} checks  │  ${GREEN}${PASS_COUNT} ✓${NC}  ${YELLOW}${WARN_COUNT} ⚠${NC}  ${RED}${FAIL_COUNT} ✗${NC}"
if [[ "$NO_INDEXNOW" == false ]]; then
  echo "IndexNow │  ${INDEXNOW_OK}/${INDEXNOW_TOTAL} submitted"
fi
echo "Completed in ${ELAPSED}s"
printf '%s\n' "───────────────────────────────────────────────────────────────"

trap - ERR
if [[ "$FAIL_COUNT" -gt 0 ]]; then
  exit 1
fi
exit 0
