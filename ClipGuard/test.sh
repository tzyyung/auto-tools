#!/bin/zsh
# Run tests with Command Line Tools only (no Xcode): swift-testing's framework
# lives in CLT but `swift test` doesn't add its search/rpath on this setup.
#   ./test.sh                 all tests (unit + scenario, ~2 min)
#   ./test.sh unit            unit tests only (fast)
#   ./test.sh scenario        scenario tests only
set -e
cd "$(dirname "$0")"
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
P=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing   # TestingMacros (@Test, #expect)
filter=()
case "$1" in
  unit) filter=(--filter ClipGuardCoreTests) ;;
  scenario) filter=(--filter ScenarioTests) ;;
esac
swift build
swift test "${filter[@]}" \
  -Xswiftc -plugin-path -Xswiftc $P \
  -Xswiftc -F -Xswiftc $F \
  -Xlinker -F -Xlinker $F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L
