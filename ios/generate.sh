#!/bin/sh
# Generates MyDiffuser.xcodeproj from project.yml, with your Apple Developer Team filled in so Xcode does not forget it each time the project is regenerated.
#
# Your Team ID (exactly 10 capital letters and digits: an ID, not the team's name; run ./generate.sh --list-teams to see the teams Xcode knows) comes from
#   - the DEVELOPMENT_TEAM environment variable, or
#   - a one-line file ios/team.local.txt (git ignores it).
# With neither, the Team stays blank, exactly as in project.yml, and you choose it in Xcode.
# Not sure what your Team ID is? Run  ./generate.sh --list-teams  to see the teams Xcode knows about, with their IDs.
# Any other arguments go to xcodegen.
set -eu
export LC_ALL=C                      # so that A-Z means exactly the capital letters (in some locales it also matches lowercase)
cd "$(dirname "$0")"

if [ "${1:-}" = "--list-teams" ]; then
  python3 - <<'PY'
import plistlib, re, subprocess
raw = subprocess.run(["defaults", "export", "com.apple.dt.Xcode", "-"], capture_output=True).stdout
teams = {}
def walk(o):
    if isinstance(o, dict):
        tid = o.get("teamID") or o.get("TeamID") or o.get("teamIdentifier")
        name = o.get("teamName") or o.get("TeamName")
        if isinstance(tid, str) and re.fullmatch(r"[A-Z0-9]{10}", tid): teams[tid] = name or teams.get(tid)
        for v in o.values(): walk(v)
    elif isinstance(o, list):
        for v in o: walk(v)
if raw: walk(plistlib.loads(raw))
if not teams: print("Xcode knows of no teams yet. Sign in with your Apple ID in Xcode > Settings > Accounts, then run this again.")
for tid, name in teams.items(): print(f"{name or '(no name)'}: {tid}")
PY
  exit 0
fi

trim() { sed -e 's/\r//g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'; }       # only the ends: a space inside a value is kept, so it fails the check below
team="$(printf '%s' "${DEVELOPMENT_TEAM:-}" | trim)"
if [ -z "$team" ] && [ -f team.local.txt ]; then team="$(head -n 1 team.local.txt | trim)"; fi

if [ -z "$team" ]; then exec xcodegen generate "$@"; fi

if ! printf '%s' "$team" | grep -Eq '^[A-Z0-9]{10}$'; then
  echo "That is not a Team ID: it must be exactly 10 capital letters and digits, not a team name. Run ./generate.sh --list-teams to see the teams Xcode knows and their IDs." >&2
  exit 1
fi

spec=project.local.generated.yml                       # a throwaway copy of project.yml with the Team filled in; git ignores it
trap 'rm -f "$spec"' EXIT
sed "s/DEVELOPMENT_TEAM: \"\"/DEVELOPMENT_TEAM: \"$team\"/" project.yml > "$spec"
grep -q "DEVELOPMENT_TEAM: \"$team\"" "$spec" || { echo "Could not set the Team: project.yml has no blank DEVELOPMENT_TEAM line." >&2; exit 1; }
xcodegen generate --spec "$spec" "$@"
