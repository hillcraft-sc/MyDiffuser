#!/bin/sh
# Generates MyDiffuser.xcodeproj from project.yml, with your Apple Developer Team filled in so Xcode does not forget it each time the project is regenerated.
#
# Your Team ID (10 capital letters and digits; developer.apple.com > Account > Membership details shows it, and after you pick the Team in Xcode once it appears
# in the project file: grep DEVELOPMENT_TEAM ios/MyDiffuser.xcodeproj/project.pbxproj) comes from
#   - the DEVELOPMENT_TEAM environment variable, or
#   - a one-line file ios/team.local.txt (git ignores it).
# With neither, the Team stays blank, exactly as in project.yml, and you choose it in Xcode.
# Any other arguments go to xcodegen.
set -eu
cd "$(dirname "$0")"

team="${DEVELOPMENT_TEAM:-}"
if [ -z "$team" ] && [ -f team.local.txt ]; then team="$(tr -d ' \t\r\n' < team.local.txt)"; fi

if [ -z "$team" ]; then exec xcodegen generate "$@"; fi

case "$team" in
  *[!A-Z0-9]*) echo "The Team ID must be capital letters and digits only (got: $team)." >&2; exit 1 ;;
esac
if [ "${#team}" -ne 10 ]; then echo "The Team ID should be 10 characters (got ${#team})." >&2; exit 1; fi

spec=project.local.generated.yml                       # a throwaway copy of project.yml with the Team filled in; git ignores it
trap 'rm -f "$spec"' EXIT
sed "s/DEVELOPMENT_TEAM: \"\"/DEVELOPMENT_TEAM: \"$team\"/" project.yml > "$spec"
grep -q "DEVELOPMENT_TEAM: \"$team\"" "$spec" || { echo "Could not set the Team: project.yml has no blank DEVELOPMENT_TEAM line." >&2; exit 1; }
xcodegen generate --spec "$spec" "$@"
