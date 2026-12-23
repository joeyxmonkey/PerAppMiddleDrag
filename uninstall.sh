#!/bin/bash

# Uninstall script for PerAppMiddleDrag.
# Never modifies global macOS trackpad settings.

set -euo pipefail

APP_NAME="PerAppMiddleDrag"
APP_PATH="/Applications/${APP_NAME}.app"
BUNDLE_ID="com.joeyxmonkey.PerAppMiddleDrag"
REMOVE_PREFS=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --remove-prefs)
            REMOVE_PREFS=true
            shift
            ;;
        --help|-h)
            echo "Usage: ./uninstall.sh [--remove-prefs]"
            echo ""
            echo "Options:"
            echo "  --remove-prefs   Also delete saved PerAppMiddleDrag preferences (UserDefaults)."
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

echo "Stopping ${APP_NAME} (if running)..."
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    pkill -x "$APP_NAME" || true
    sleep 1
fi

if [ -d "$APP_PATH" ]; then
    echo "Removing ${APP_PATH}..."
    rm -rf "$APP_PATH"
    echo "Removed ${APP_PATH}."
else
    echo "${APP_PATH} not found (already removed)."
fi

if [ "$REMOVE_PREFS" = true ]; then
    echo "Removing preferences for ${BUNDLE_ID}..."
    defaults delete "$BUNDLE_ID" 2>/dev/null || true
    rm -f "$HOME/Library/Preferences/${BUNDLE_ID}.plist"
fi

echo ""
echo "Uninstall complete. Global trackpad settings were NOT modified."
echo "Optional manual cleanup:"
echo "  - System Settings -> Privacy & Security -> Accessibility (remove PerAppMiddleDrag entry)"
echo "  - System Settings -> General -> Login Items (if Launch at Login was enabled)"
