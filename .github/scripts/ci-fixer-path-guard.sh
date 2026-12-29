#!/usr/bin/env bash
# Path guard for the automated CI fixer: reads the changed paths on stdin (one per line, e.g. `git diff --name-only --no-renames`)
# and exits non-zero if ANY of them is off limits. Matching is case-insensitive.
# Forbidden: anything under .github/ ; migrations/ or db/migrate ; .env* ; *.pem ; *.key ; any path containing
# "secrets" or "credentials" ; CLAUDE.md / AGENTS.md ; .claude/ ; plus any path with a ".." segment or an absolute path.
# rc: 0 all paths allowed (an empty list is allowed) . 1 at least one forbidden path (they are listed on stderr).
# Test: ci-fixer-path-guard.test.sh
set -uo pipefail
bad=0
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%$'\r'}
  [ -n "$line" ] || continue
  p=$(printf '%s' "$line" | tr '[:upper:]' '[:lower:]')
  base=${p##*/}
  why=""
  case "/$p/" in */../*) why="path traversal (..)" ;; esac
  case "$p" in /*) why="absolute path" ;; esac
  case "/$p" in */.github/*) why=".github/" ;; esac
  case "/$p" in */migrations/*) why="migrations/" ;; esac
  case "/$p" in */db/migrate|*/db/migrate/*) why="db/migrate" ;; esac
  case "$base" in .env*) why=".env file" ;; *.pem) why="*.pem" ;; *.key) why="*.key" ;; claude.md|agents.md) why="agent instructions file" ;; esac
  case "/$p" in */.claude/*) why=".claude/" ;; esac
  case "$p" in *secrets*|*credentials*) why="secrets/credentials in path" ;; esac
  if [ -n "$why" ]; then echo "ci-fixer-path-guard: forbidden path '$line' ($why)" >&2; bad=1; fi
done
exit "$bad"
