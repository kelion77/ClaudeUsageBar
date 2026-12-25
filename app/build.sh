#!/bin/bash

# Build script for ClaudeUsageBar
set -euo pipefail

# SwiftUI's macros (@State etc.) need the plugins that ship with Xcode, not with the
# Command Line Tools. Use Xcode for this build when it is installed.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

echo "Building ClaudeUsageBar..."

# Create fresh build directory (delete any stale build to avoid accumulated xattrs
# from prior signs, which can cause "resource fork / detritus" errors on codesign).
rm -rf build
mkdir -p build

# Create app bundle structure first
APP_NAME="ClaudeUsageBar.app"
APP_PATH="build/$APP_NAME"

mkdir -p "$APP_PATH/Contents/MacOS"
mkdir -p "$APP_PATH/Contents/Resources"

# Copy Info.plist
cp Info.plist "$APP_PATH/Contents/"

# Create icon if it doesn't exist
if [ ! -f "ClaudeUsageBar.icns" ]; then
    echo "Creating app icon..."
    ./make_app_icon.sh >/dev/null 2>&1
fi

# Copy icon to Resources
if [ -f "ClaudeUsageBar.icns" ]; then
    cp ClaudeUsageBar.icns "$APP_PATH/Contents/Resources/"
    # Update Info.plist to reference icon
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string ClaudeUsageBar" "$APP_PATH/Contents/Info.plist" 2>/dev/null || \
    /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile ClaudeUsageBar" "$APP_PATH/Contents/Info.plist"
fi

# Compile the Swift app for arm64
swiftc -parse-as-library -o "$APP_PATH/Contents/MacOS/ClaudeUsageBar_arm64" \
    ClaudeUsageBar.swift MenuBarTitle.swift UsageSnapshot.swift ClaudeCodeLogin.swift \
    -framework SwiftUI \
    -framework AppKit \
    -framework WebKit \
    -target arm64-apple-macos12.0

# Compile for x86_64 (Intel)
swiftc -parse-as-library -o "$APP_PATH/Contents/MacOS/ClaudeUsageBar_x86_64" \
    ClaudeUsageBar.swift MenuBarTitle.swift UsageSnapshot.swift ClaudeCodeLogin.swift \
    -framework SwiftUI \
    -framework AppKit \
    -framework WebKit \
    -target x86_64-apple-macos12.0

# Create universal binary
lipo -create -output "$APP_PATH/Contents/MacOS/ClaudeUsageBar" \
    "$APP_PATH/Contents/MacOS/ClaudeUsageBar_arm64" \
    "$APP_PATH/Contents/MacOS/ClaudeUsageBar_x86_64"

# Clean up individual arch binaries
rm "$APP_PATH/Contents/MacOS/ClaudeUsageBar_arm64"
rm "$APP_PATH/Contents/MacOS/ClaudeUsageBar_x86_64"

# Create PkgInfo file
echo -n "APPL????" > "$APP_PATH/Contents/PkgInfo"

# Set proper permissions first
chmod 755 "$APP_PATH/Contents/MacOS/ClaudeUsageBar"

# Clean any "detritus" that codesign rejects: extended attributes, ._files, .DS_Store
# (best effort: a failure here must not stop the build)
xattr -cr "$APP_PATH" || true
find "$APP_PATH" -name '._*' -delete 2>/dev/null || true
find "$APP_PATH" -name '.DS_Store' -delete 2>/dev/null || true
dot_clean "$APP_PATH" 2>/dev/null || true

# Signing identity: SIGN_IDENTITY if set, else the local "ClaudeUsageBar Local" identity when
# it exists, else ad-hoc ("-"). Set it to a real identity (e.g. a Developer ID Application
# certificate) to sign for distribution. The hardened runtime is only enabled for a real
# identity.
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    # Prefer the stable local identity (keeps the Accessibility permission across
    # rebuilds); fall back to ad-hoc when it is not in the keychain.
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if grep -q '"ClaudeUsageBar Local"' <<< "$IDENTITIES"; then
        SIGN_IDENTITY="ClaudeUsageBar Local"
    else
        SIGN_IDENTITY="-"
    fi
fi
SIGN_OPTIONS=()
if [ "$SIGN_IDENTITY" != "-" ]; then
    SIGN_OPTIONS=(--options runtime)
fi
if codesign --force --deep ${SIGN_OPTIONS[@]+"${SIGN_OPTIONS[@]}"} --sign "$SIGN_IDENTITY" "$APP_PATH"; then
    echo "✅ App signed with identity: $SIGN_IDENTITY"
    VERIFY_OUTPUT="$(codesign --verify --verbose=2 "$APP_PATH" 2>&1 || true)"
    if grep -q "valid on disk" <<< "$VERIFY_OUTPUT"; then
        echo "✅ Signature verified"
    else
        echo "❌ Signature verification failed — fix before shipping" >&2
        exit 1
    fi
else
    echo "❌ Signing with identity '$SIGN_IDENTITY' failed." >&2
    echo "   Fix the cause above (often: stale xattrs / ._files / cert not in keychain) and re-run." >&2
    exit 1
fi

echo "Build successful!"
echo "App bundle created at: $APP_PATH"
