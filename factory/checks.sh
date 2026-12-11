#!/usr/bin/env bash
# Run the same Swift 6 package checks as CI, with complete concurrency checking.
# CI provisions its Swift toolchain via mise. On a developer Mac, use the
# selected Xcode toolchain when the pinned mise toolchain is unavailable.
set -euo pipefail
if command -v mise >/dev/null && mise which swift >/dev/null 2>&1; then
    swift_command=(mise exec -- swift)
elif [[ "$(uname -s)" == Darwin ]]; then
    swift_command=(xcrun swift)
else
    swift_command=(swift)
fi
"${swift_command[@]}" build -Xswiftc -strict-concurrency=complete
"${swift_command[@]}" test -Xswiftc -strict-concurrency=complete
git diff --check
