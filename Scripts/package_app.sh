#!/bin/bash
# Builds a release binary and wraps it in dist/Headroom.app (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Headroom"
APP="dist/Headroom.app"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Headroom"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Assets.car "$APP/Contents/Resources/Assets.car"

# A build from a linked git worktree is a development instance: it gets its own
# bundle id (so its own settings) and shows its branch, so it can run next to
# the real app and next to other worktrees' builds. See DevInstance.swift.
GIT_DIR="$(git rev-parse --absolute-git-dir 2>/dev/null || true)"
GIT_COMMON_DIR="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
if [ "$GIT_DIR" != "$GIT_COMMON_DIR" ]; then
    PLIST="$APP/Contents/Info.plist"
    BRANCH="$(git branch --show-current)"
    [ -n "$BRANCH" ] || BRANCH="$(git rev-parse --short HEAD)"
    SLUG="$(basename "$PWD" | tr -c 'A-Za-z0-9-\n' '-')"
    BASE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleIdentifier $BASE_ID.dev.$SLUG" \
        -c "Add :HeadroomDevInstance string $BRANCH" \
        "$PLIST"
    echo "Development build for $BRANCH ($BASE_ID.dev.$SLUG)"
fi

codesign --force --sign - "$APP"

echo "Built $APP"
echo "Run it with: open $APP"
