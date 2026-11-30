#!/bin/sh
# Tests generate.sh in a throwaway copy of this folder (the real project and your team.local.txt are never touched).
# Note: the names below ("Brie Better") are made up on purpose to be ones the original, locale-dependent check wrongly accepted once the space was removed.
# Usage: ios/test-generate.sh
set -u
cd "$(dirname "$0")"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
cp -R project.yml generate.sh App Core Tests UITests "$work"/
cd "$work"
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1 (expected '$2', got '$3')"; fi; }
teamline() { grep -h "DEVELOPMENT_TEAM = " MyDiffuser.xcodeproj/project.pbxproj 2>/dev/null | tr -d '\t;' | sort -u | tr '\n' '|'; }
run() { rm -rf MyDiffuser.xcodeproj; env -u DEVELOPMENT_TEAM ./generate.sh >/dev/null 2>&1; echo $?; }

rm -f team.local.txt
check "no team anywhere: generates, team blank" "0 DEVELOPMENT_TEAM = \"\"|" "$(run) $(teamline)"
printf 'ABCDE12345\n' > team.local.txt
check "a valid ID from the file is used" "0 DEVELOPMENT_TEAM = ABCDE12345|" "$(run) $(teamline)"
check "regenerating keeps it" "0 DEVELOPMENT_TEAM = ABCDE12345|" "$(run) $(teamline)"
printf '  ABCDE12345  \r\n' > team.local.txt
check "spaces and a Windows line ending around the ID are fine" "0 DEVELOPMENT_TEAM = ABCDE12345|" "$(run) $(teamline)"
printf 'Brie Better\n' > team.local.txt
check "a team NAME is refused (the bug that let one through)" "1 " "$(run) $(teamline)"
printf 'BrieBetter\n' > team.local.txt
check "ten letters that are not capitals+digits are refused" "1 " "$(run) $(teamline)"
printf 'abcde12345\n' > team.local.txt
check "lowercase is refused" "1 " "$(run) $(teamline)"
printf 'ABCDE 2345\n' > team.local.txt
check "a space inside is refused" "1 " "$(run) $(teamline)"
printf 'ABCDE1234\n' > team.local.txt
check "nine characters are refused" "1 " "$(run) $(teamline)"
printf 'ABCDE123456\n' > team.local.txt
check "eleven characters are refused" "1 " "$(run) $(teamline)"
printf 'ABCDE1234!\n' > team.local.txt
check "a symbol is refused" "1 " "$(run) $(teamline)"
rm -f team.local.txt; rm -rf MyDiffuser.xcodeproj
check "the environment variable works too" "0 DEVELOPMENT_TEAM = ZYXWV98765|" "$(env DEVELOPMENT_TEAM=ZYXWV98765 ./generate.sh >/dev/null 2>&1; echo $?) $(teamline)"
check "and a bad one in the environment is refused" "1" "$(env DEVELOPMENT_TEAM='Brie Better' ./generate.sh >/dev/null 2>&1; echo $?)"
[ -e project.local.generated.yml ] && { fail=$((fail + 1)); echo "FAIL: the throwaway spec was left behind"; } || pass=$((pass + 1))
echo "generate.sh: $pass checks passed, $fail failed"
[ "$fail" -eq 0 ]
