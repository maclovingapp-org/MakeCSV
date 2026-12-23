#!/bin/zsh
# Renders every screen offscreen (light and dark) and copies the PNGs to build/snapshots.
# ONBOARDING=1 also renders the onboarding pages (the test host then crashes after writing them; see SnapshotTests).
# Nothing is shown on screen: the test host runs without windows or a Dock icon.
set -e
cd "$(dirname "$0")/.."
TEST_RUNNER_MAKECSV_ONBOARDING="${ONBOARDING:-0}" xcodebuild -project MakeCSV.xcodeproj -scheme MakeCSV -derivedDataPath build/DerivedData test \
  -only-testing:MakeCSVTests/SnapshotTests 2>&1 | awk '/error:|✘|TEST (SUCCEEDED|FAILED)/'
mkdir -p build/snapshots
cp ~/Library/Containers/com.macloving.makecsv/Data/tmp/snapshots/*.png build/snapshots/
mkdir -p build/snapshots/onboarding
cp ~/Library/Containers/com.macloving.makecsv/Data/tmp/snapshots/onboarding/*.png build/snapshots/onboarding/ 2>/dev/null || true
ls build/snapshots
