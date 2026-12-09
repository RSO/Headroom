#!/bin/bash
# Builds committed local main in a separate cache directory, installs it to
# /Applications/Headroom.app, and relaunches it.
#
# Usage:
#   bash Scripts/install.sh [--force] [ref]
#
# Defaults to refs/heads/main (so uncommitted changes, feature branches and
# linked worktrees never affect the installed app). Never fetches from a remote.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"
SCRIPT="$ROOT/Scripts/install.sh"

APP="/Applications/Headroom.app"
EXECUTABLE_RE='^/Applications/Headroom\.app/Contents/MacOS/Headroom($|[[:space:]])'
WORK="$HOME/Library/Caches/Headroom-install"

usage() {
    cat <<'EOF'
Usage: bash Scripts/install.sh [--force] [ref]

Builds a committed revision (default: local main) outside the working tree,
installs it to /Applications/Headroom.app, and relaunches the app.

Options:
  --force     Rebuild and reinstall even if that commit is already installed.
  -h, --help  Show this help.
EOF
}

FORCE=0
REF=""
for arg in "$@"; do
    case "$arg" in
        --force)
            FORCE=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $arg" >&2
            usage >&2
            exit 64
            ;;
        *)
            if [ -n "$REF" ]; then
                echo "Unexpected argument: $arg" >&2
                usage >&2
                exit 64
            fi
            REF="$arg"
            ;;
    esac
done

# Serialize concurrent installs (for example, parallel worktrees updating main).
if [ "${HEADROOM_INSTALL_LOCKED:-0}" -ne 1 ]; then
    mkdir -p "$WORK"
    export HEADROOM_INSTALL_LOCKED=1
    exec lockf -k "$WORK/lock" /bin/bash "$SCRIPT" ${1+"$@"}
fi

target_ref="${REF:-refs/heads/main}"
commit="$(git rev-parse --verify --quiet "${target_ref}^{commit}" || true)"
if [ -z "$commit" ]; then
    if [ -z "$REF" ]; then
        echo "No local main branch found in $ROOT. Pass a ref (e.g. HEAD) to install another commit." >&2
    else
        echo "Could not resolve commit: $REF" >&2
    fi
    exit 1
fi

installed_commit() {
    [ -f "$APP/Contents/Info.plist" ] || return 0
    /usr/libexec/PlistBuddy -c 'Print :HeadroomCommit' "$APP/Contents/Info.plist" 2>/dev/null || true
}

quit_installed_app() {
    pkill -f "$EXECUTABLE_RE" 2>/dev/null || true
    for _ in $(seq 30); do
        pgrep -f "$EXECUTABLE_RE" >/dev/null 2>&1 || return 0
        sleep 0.1
    done
}

if [ "$FORCE" -ne 1 ] && [ "$commit" = "$(installed_commit)" ]; then
    echo "Headroom is already installed at ${commit:0:7}."
    if ! pgrep -f "$EXECUTABLE_RE" >/dev/null 2>&1; then
        open "$APP"
    fi
    exit 0
fi

echo "Building Headroom (${commit:0:7})..."
src="$WORK/src"
mkdir -p "$src"
# Keep .build so SwiftPM can reuse compiled caches; replace the sources.
find "$src" -mindepth 1 -maxdepth 1 ! -name .build -exec rm -rf {} +
git archive "$commit" | tar -x -C "$src"

# Outside a git checkout, package_app.sh builds the real app, not a dev instance.
bash "$src/Scripts/package_app.sh"

built="$src/dist/Headroom.app"
/usr/libexec/PlistBuddy -c "Add :HeadroomCommit string $commit" "$built/Contents/Info.plist"
codesign --force --sign - "$built"

# Replace only after the build succeeds, then restart only the installed copy.
rm -rf "$APP"
mv "$built" "$APP"
quit_installed_app
open "$APP"

echo "Installed Headroom (${commit:0:7}) to $APP"
