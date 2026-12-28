#!/usr/bin/env bash
# Tests for claude-account: fake HOME, fake logins, no network.
set -u
SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/claude-account"
unset XDG_STATE_HOME
ROOT=$(mktemp -d); trap 'rm -rf "$ROOT"' EXIT
PASS=0; FAIL=0
eq() { if [ "$1" = "$2" ]; then PASS=$((PASS + 1)); echo "  PASS: $3"; else FAIL=$((FAIL + 1)); echo "  FAIL: $3 (expected '$2', got '$1')" >&2; fi; }

login() { printf '{"claudeAiOauth":{"accountUuid":"%s","accessToken":"at-%s","refreshToken":"%s","refreshTokenExpiresAt":%s}}' "$1" "$2" "$2" "${3:-4102444800000}"; }
who() { printf '{"oauthAccount":{"accountUuid":"%s"},"keep":"%s"}' "$1" "$2"; }
rt() { jq -r '.claudeAiOauth.refreshToken' "$1" 2>/dev/null || echo none; }
# ~/.claude on B (login b1), pro1 = A (a1), pro2 = B (b2): the real setup.
setup() {
    export HOME="$ROOT/$1"; C="$HOME/.claude"; I="$HOME/.ccs/instances"; S="$HOME/.local/state/noctalia-claudecode/logins"
    mkdir -p "$C" "$I/pro1" "$I/pro2"
    login B b1 | jq '.mcpOAuth = {x: 1}' >"$C/.credentials.json"; who B main >"$HOME/.claude.json"
    login A a1 >"$I/pro1/.credentials.json"; who A one >"$I/pro1/.claude.json"
    login B b2 >"$I/pro2/.credentials.json"; who B two >"$I/pro2/.claude.json"
}
tokens() { find "$HOME" -type f -name '*.json' -exec jq -r '.claudeAiOauth.refreshToken // empty' {} + | sort | paste -sd' '; }

echo "=== switch and back ==="
setup roundtrip
eq "$(bash "$SCRIPT" use pro1)" "A" "prints the new account"
eq "$(rt "$C/.credentials.json") $(jq -r '.oauthAccount.accountUuid + " " + .keep' "$HOME/.claude.json")" "a1 A main" "login and identity change, the rest of .claude.json stays"
eq "$(jq -c .mcpOAuth "$C/.credentials.json")" '{"x":1}' "MCP logins stay"
eq "$(rt "$S/B.json") $(rt "$I/pro2/.credentials.json")" "b1 b2" "the leaving login goes to the reserve, pro2 keeps its own"
eq "$(tokens)" "a1 b1 b2" "every login exists exactly once"
eq "$(stat -c %a "$C/.credentials.json" "$S/B.json" | paste -sd' ')" "600 600" "private files"
jq '.claudeAiOauth.refreshToken = "a1-renewed"' "$C/.credentials.json" >"$C/t" && mv "$C/t" "$C/.credentials.json"
eq "$(bash "$SCRIPT" use pro2)" "B" "back"
eq "$(rt "$C/.credentials.json") $(rt "$I/pro1/.credentials.json")" "b1 a1-renewed" "the renewed login goes home, not an old copy"
eq "$(tokens)" "a1-renewed b1 b2" "still exactly once"
eq "$(cut -d' ' -f2- "$C/account-switches" | paste -sd,)" "switch A B,switch B A" "both switches are recorded"
eq "$(bash "$SCRIPT" use pro2; wc -l <"$C/account-switches")" "$(printf 'B\n2')" "already there: nothing moves"
eq "$(find "$HOME" -name '*.lock' -type d; find "$HOME" -name '.claude-account.*')" "" "no lock or temporary file left"

echo "=== refusals leave everything as it was ==="
setup refuse
login A a1 1000 >"$I/pro1/.credentials.json"; before=$(find "$HOME" -name '*.json' -exec sha256sum {} + | sort)
eq "$(bash "$SCRIPT" use pro1 2>&1)" "login_needed" "a login past its month"
eq "$(bash "$SCRIPT" use nope 2>&1)" "no_profile" "unknown profile"
eq "$(bash "$SCRIPT" use ../x 2>&1)" "usage" "no path as a profile"
mkdir "$C.lock"; eq "$(bash "$SCRIPT" use pro2 2>&1)" "busy" "Claude Code holds its lock"
eq "$([ -d "$C.lock" ] && echo kept)" "kept" "someone else's lock is not removed"; rmdir "$C.lock"
eq "$(find "$HOME" -name '*.json' -exec sha256sum {} + | sort)" "$before" "files untouched"

echo "=== ~/.claude signed out ==="
setup out; rm "$C/.credentials.json"
eq "$(bash "$SCRIPT" use pro1) $(rt "$C/.credentials.json") $(tokens)" "A a1 a1 b2" "the login is brought in"

echo; echo "Results: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
