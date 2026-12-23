#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 Shared/Link.swift Tests/main.swift -o "$tmp/check"
"$tmp/check"
"$tmp/check" --wrong-key
for target in DeskHost DeskMobile; do
    sdk=macosx
    if [[ "$target" == DeskMobile ]]; then sdk=iphoneos; fi
    xcodebuild -project DeskLink.xcodeproj -target "$target" -sdk "$sdk" -configuration Debug CODE_SIGNING_ALLOWED=NO SYMROOT="$tmp/build" OBJROOT="$tmp/obj" build
done
