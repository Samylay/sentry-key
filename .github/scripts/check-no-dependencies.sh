#!/bin/bash
# Fails if the repository depends on anything other than Apple's frameworks
# and its own local packages. CLAUDE.md forbids adding a dependency without
# vetting it: this makes adding one visible in CI instead of silent.
#
# It looks for each usual way a Swift project pulls one in: a remote
# SwiftPM package, its resolved pins, a remote package in the Xcode project,
# CocoaPods and Carthage.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
status=0
complain() {
    echo "dependency check: $*" >&2
    status=1
}

while IFS= read -r -d '' manifest; do
    # Local packages are declared with `path:`; `url:` and `id:` fetch code.
    if grep -nE '\.package\([^)]*\b(url|id):' "$manifest"; then
        complain "$manifest declares a remote package"
    fi
done < <(git ls-files -z -- '*Package.swift')

while IFS= read -r -d '' project; do
    if grep -n 'XCRemoteSwiftPackageReference' "$project"; then
        complain "$project references a remote package"
    fi
done < <(git ls-files -z -- '*.pbxproj')

# Resolved pins only exist when a remote package does.
pins=$(git ls-files -- '*Package.resolved')
[ -z "$pins" ] || complain "remote package pins are committed: $pins"

others=$(git ls-files -- '*Podfile' '*Podfile.lock' '*Cartfile' '*Cartfile.resolved')
[ -z "$others" ] || complain "CocoaPods or Carthage files are committed: $others"

if [ "$status" -eq 0 ]; then
    echo "dependency check: Apple frameworks and local packages only"
fi
exit "$status"
