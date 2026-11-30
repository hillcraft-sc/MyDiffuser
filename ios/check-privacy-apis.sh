#!/bin/sh
# Looks in the app's source for the other Apple APIs that need a declared reason in PrivacyInfo.xcprivacy (file timestamps, system boot time, disk space,
# active keyboards). The app uses only UserDefaults, which is declared. Run this after adding code that touches files, the clock hardware or the disk.
cd "$(dirname "$0")"
pattern='systemUptime|mach_absolute_time|creationDate|modificationDate|contentModificationDateKey|creationDateKey|fileModificationDate|fileCreationDate|statfs|statvfs|volumeAvailableCapacity|volumeTotalCapacity|systemFreeSize|NSFileSystemFreeSize|activeInputModes|UITextInputMode|getattrlist|fstat|[^a-zA-Z_]stat\('
if grep -rnE "$pattern" App Core; then
  echo "These use APIs that need a reason in App/PrivacyInfo.xcprivacy: declare them (Apple's list of required-reason APIs) before uploading." >&2; exit 1
fi
echo "No other required-reason APIs found in App/ or Core/ (UserDefaults is declared in App/PrivacyInfo.xcprivacy)."
