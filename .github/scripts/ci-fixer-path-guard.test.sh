#!/usr/bin/env bash
# Tests for ci-fixer-path-guard.sh (reads changed paths on stdin, one per line; rc != 0 if any is forbidden).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SUT="$HERE/ci-fixer-path-guard.sh"
pass=0; fail=0
check() { # check <ok|deny> <path-list with \n escapes> <name>
  local want=$1 input=$2 name=$3 rc out
  out=$(printf "%b" "$input" | bash "$SUT" 2>&1); rc=$?
  if { [ "$want" = ok ] && [ $rc = 0 ]; } || { [ "$want" = deny ] && [ $rc != 0 ]; }; then echo "ok   - $name"; pass=$((pass+1))
  else echo "FAIL - $name (rc=$rc, wanted $want)"; printf "%s\n" "${out//$'\n'/$'\n       '}"; fail=$((fail+1)); fi
}
# allowed
check ok "app/models/user.rb\n" "plain source file"
check ok "src/a.py\ntests/test_a.py\nREADME.md\ndocs/guide.md\n" "several ordinary files"
check ok "my dir/some file.rb\n" "spaces in an allowed path"
check ok "docs/github-actions.md\nsrc/dotgithub/x.rb\n" "names that merely resemble forbidden ones"
check ok "lib/environment.rb\nlib/envelope.rb\n" "env-like names that are not .env*"
check ok "src/keys.rb\nsrc/monkey.rb\n" "key-like names that are not *.key"
check ok "" "empty diff is allowed by the guard (emptiness is checked elsewhere)"
# forbidden
check deny ".github/workflows/ci.yml\n" ".github/ workflow"
check deny ".github/scripts/x.sh\n" ".github/ script"
check deny "sub/.github/x.yml\n" ".github/ nested"
check deny "migrations/001_init.sql\n" "migrations/ at root"
check deny "service/migrations/002.sql\n" "migrations/ nested"
check deny "db/migrate/20260101_add.rb\n" "db/migrate"
check deny "api/db/migrate/x.rb\n" "db/migrate nested"
check deny ".env\n" ".env"
check deny ".env.production\n" ".env.production"
check deny "config/.env.local\n" ".env nested"
check deny "certs/server.pem\n" "*.pem"
check deny "certs/server.key\n" "*.key"
check deny "config/secrets.yml\n" "secrets in path"
check deny "config/secrets/prod.txt\n" "secrets/ dir"
check deny "aws/credentials\n" "credentials file"
check deny "app/credentials/x.rb\n" "credentials dir"
check deny "CLAUDE.md\n" "CLAUDE.md"
check deny "sub/AGENTS.md\n" "AGENTS.md nested"
check deny ".claude/settings.json\n" ".claude/"
check deny "x/.claude/commands/a.md\n" ".claude/ nested"
# case, traversal, spaces, mixed with allowed
check deny ".GitHub/workflows/ci.yml\n" "mixed-case .GitHub/"
check deny "Config/SECRETS.yml\n" "upper-case SECRETS"
check deny "claude.md\n" "lower-case claude.md"
check deny "Server.PEM\n" "upper-case .PEM"
check deny "Db/Migrate/x.rb\n" "mixed-case Db/Migrate"
check deny "src/../.github/x.yml\n" "../ traversal into .github"
check deny "../outside.txt\n" "leading ../"
check deny "a/b/../../c.rb\n" "any .. segment is rejected even if it lands on an allowed path"
check deny "/etc/passwd\n" "absolute path"
check deny "my dir/.github/x.yml\n" "spaces then .github/"
check deny "app/a.rb\n.github/x\napp/b.rb\n" "one forbidden among allowed"
check deny "app/a.rb\nconfig/credentials.yml.enc\n" "credentials.yml.enc"
check deny "app/a.rb\r\n.github/x\r\n" "CRLF line endings do not hide a path"
echo "---"; echo "path-guard tests: $pass ok, $fail fail"; [ "$fail" = 0 ]
