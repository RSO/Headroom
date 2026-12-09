#!/bin/bash
# Keeps an installed Headroom.app that follows the main branch.
#
#   install    Build main, put it in /Applications, and add two launchd agents:
#              one starts the app at login and restarts it after a crash, the
#              other installs a new build when main moves.
#   update     Install the newest main if it is not installed yet. The second
#              agent runs this; it is safe to run by hand.
#   status     Show what is installed and whether the agents are loaded.
#   uninstall  Remove the agents and quit the app. Leaves the app in place.
#
# The build is made from the committed main in a separate directory, so
# uncommitted changes, other branches and other checkouts do not affect it.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"
SCRIPT="$ROOT/Scripts/autoupdate.sh"

APP="/Applications/Headroom.app"
EXECUTABLE="$APP/Contents/MacOS/Headroom"
APP_LABEL="local.headroom"
UPDATE_LABEL="local.headroom.update"
AGENTS="$HOME/Library/LaunchAgents"
WORK="$HOME/Library/Caches/$UPDATE_LABEL"
LOG="$HOME/Library/Logs/Headroom-update.log"
DOMAIN="gui/$(id -u)"

# The commit to install: main here, or origin/main when that is ahead of it
# (changes merged on GitHub, or a machine that only follows the remote).
target_commit() {
    GIT_TERMINAL_PROMPT=0 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 \
        fetch --quiet origin main 2>/dev/null || true
    local here remote
    here="$(git rev-parse --verify --quiet refs/heads/main || true)"
    remote="$(git rev-parse --verify --quiet refs/remotes/origin/main || true)"
    if [ -z "$here" ]; then
        echo "$remote"
    elif [ -n "$remote" ] && git merge-base --is-ancestor "$here" "$remote"; then
        echo "$remote"
    else
        echo "$here"
    fi
}

installed_commit() {
    [ -f "$APP/Contents/Info.plist" ] || return 0
    /usr/libexec/PlistBuddy -c 'Print :HeadroomCommit' "$APP/Contents/Info.plist" 2>/dev/null || true
}

loaded() {
    launchctl print "$DOMAIN/$1" >/dev/null 2>&1
}

build_and_install() {
    local commit="$1" src="$WORK/src"
    mkdir -p "$src"
    # Keep .build so the compiler can reuse its caches; replace the sources.
    find "$src" -mindepth 1 -maxdepth 1 ! -name .build -exec rm -rf {} +
    git archive "$commit" | tar -x -C "$src"
    # Outside a git checkout package_app.sh makes the real app, not a
    # development instance.
    bash "$src/Scripts/package_app.sh"

    local built="$src/dist/Headroom.app"
    /usr/libexec/PlistBuddy -c "Add :HeadroomCommit string $commit" "$built/Contents/Info.plist"
    codesign --force --sign - "$built"

    # Move, do not copy over: the running app keeps its old files until it quits.
    rm -rf "$APP"
    mv "$built" "$APP"
    if loaded "$APP_LABEL"; then
        launchctl kickstart -k "$DOMAIN/$APP_LABEL"
    fi
}

update() {
    local commit
    while :; do
        commit="$(target_commit)"
        [ -n "$commit" ] || { echo "No main branch found in $ROOT" >&2; return 1; }
        [ "$commit" != "$(installed_commit)" ] || return 0
        # Do not rebuild a commit that already failed; wait for the next one.
        [ "$commit" != "$(cat "$WORK/failed-commit" 2>/dev/null)" ] || return 1

        echo "$(date '+%Y-%m-%d %H:%M:%S') Installing ${commit:0:7}"
        # In a subshell and outside `if`, so the first failing step stops the
        # build before the installed app is touched.
        local result=0
        set +e
        (set -e; build_and_install "$commit")
        result=$?
        set -e
        if [ "$result" -eq 0 ]; then
            rm -f "$WORK/failed-commit"
            echo "$(date '+%Y-%m-%d %H:%M:%S') Installed ${commit:0:7}"
        else
            echo "$commit" > "$WORK/failed-commit"
            echo "$(date '+%Y-%m-%d %H:%M:%S') Build of ${commit:0:7} failed, keeping the installed app" >&2
            osascript -e "display notification \"Could not build main (${commit:0:7}). The installed app was not updated.\" with title \"Headroom\"" >/dev/null 2>&1 || true
            return 1
        fi
        # main may have moved during the build: check again.
    done
}

write_agents() {
    local bundle_id git_dir
    bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
    git_dir="$(git rev-parse --path-format=absolute --git-common-dir)"
    mkdir -p "$AGENTS" "$(dirname "$LOG")"

    cat > "$AGENTS/$APP_LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$APP_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$EXECUTABLE</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <!-- Restart after a crash, but stay quit when the user chooses Quit. -->
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>AssociatedBundleIdentifiers</key>
    <string>$bundle_id</string>
</dict>
</plist>
EOF

    cat > "$AGENTS/$UPDATE_LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$UPDATE_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$SCRIPT</string>
        <string>update</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <!-- Runs when main moves in this repository, in any worktree. -->
    <key>WatchPaths</key>
    <array>
        <string>$git_dir/refs/heads/main</string>
        <string>$git_dir/packed-refs</string>
    </array>
    <!-- And every 15 minutes, to pick up changes on the remote. -->
    <key>StartInterval</key>
    <integer>900</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>$LOG</string>
    <key>StandardErrorPath</key>
    <string>$LOG</string>
    <key>AssociatedBundleIdentifiers</key>
    <string>$bundle_id</string>
</dict>
</plist>
EOF
}

unload() {
    loaded "$1" || return 0
    launchctl bootout "$DOMAIN/$1" 2>/dev/null || true
    # bootout returns before the agent is gone; loading it again too soon fails.
    for _ in $(seq 50); do
        loaded "$1" || return 0
        sleep 0.1
    done
}

# Quits a copy of the installed app that launchd did not start.
quit_installed_app() {
    pkill -f "^$EXECUTABLE\$" 2>/dev/null || true
}

case "${1:-}" in
    install)
        if [ "$(git rev-parse --absolute-git-dir)" != "$(git rev-parse --path-format=absolute --git-common-dir)" ]; then
            echo "Run this from the main checkout, not from a linked worktree." >&2
            exit 1
        fi
        mkdir -p "$WORK"
        rm -f "$WORK/failed-commit"
        unload "$UPDATE_LABEL"
        lockf -k "$WORK/lock" /bin/bash "$SCRIPT" locked-update
        unload "$APP_LABEL"
        quit_installed_app
        write_agents
        launchctl bootstrap "$DOMAIN" "$AGENTS/$APP_LABEL.plist"
        launchctl bootstrap "$DOMAIN" "$AGENTS/$UPDATE_LABEL.plist"
        echo "Headroom is installed in $APP and follows main."
        echo "Update log: $LOG"
        ;;
    update)
        mkdir -p "$WORK"
        # One update at a time, whether launchd or a person started it.
        exec lockf -k "$WORK/lock" /bin/bash "$SCRIPT" locked-update
        ;;
    locked-update)
        update
        ;;
    status)
        installed="$(installed_commit)"
        target="$(target_commit)"
        echo "Installed: ${installed:-nothing}"
        echo "main:      ${target:-not found}"
        if [ "$target" = "$(cat "$WORK/failed-commit" 2>/dev/null)" ]; then
            echo "The build of main failed. See $LOG"
        fi
        for label in "$APP_LABEL" "$UPDATE_LABEL"; do
            if loaded "$label"; then echo "$label: loaded"; else echo "$label: not loaded"; fi
        done
        if pgrep -f "^$EXECUTABLE\$" >/dev/null; then echo "App: running"; else echo "App: not running"; fi
        ;;
    uninstall)
        unload "$UPDATE_LABEL"
        unload "$APP_LABEL"
        quit_installed_app
        rm -f "$AGENTS/$APP_LABEL.plist" "$AGENTS/$UPDATE_LABEL.plist"
        rm -rf "$WORK"
        echo "Removed the launchd agents. $APP is still there; delete it if you no longer want it."
        ;;
    *)
        echo "Usage: bash Scripts/autoupdate.sh install | update | status | uninstall" >&2
        exit 64
        ;;
esac
