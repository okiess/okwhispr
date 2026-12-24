#!/bin/zsh
# Builds OkWhispr and installs it to ~/Applications/OkWhispr.app.
# Build products live in ~/Library/Developer/OkWhispr, outside the repo.
#
# Usage: ./build.sh            release build, install
#        ./build.sh --debug    debug build, install
#        ./build.sh --dmg     build, install, and create a distributable DMG
#        ./build.sh --open     install, then quit the running copy and open the new one
set -euo pipefail
here=${0:A:h}
name="OkWhispr"
scratch="$HOME/Library/Developer/$name/build"
config=release
[[ " $* " == *" --debug "* ]] && config=debug
dmg=0
[[ " $* " == *" --dmg "* ]] && dmg=1

# Load signing / notarization credentials from .env.signing when present
# (gitignored via .env*). Provides DEVELOPER_ID_APPLICATION and, for
# NOTARIZE=1, APPLE_ID / APPLE_TEAM_ID / APPLE_APP_PASSWORD.
if [[ -f "$here/.env.signing" ]]; then
	source "$here/.env.signing"
fi

# Signing identity, resolved in priority order:
#   1. DEVELOPER_ID_APPLICATION from .env.signing   -> Developer ID (default)
#   2. SIGN_IDENTITY environment override
#   3. auto-detected "Apple Development:" identity
#   4. ad hoc ("-") when no certificate is available
# NOTE: permissions (Accessibility, Microphone) are tied to the signature and
# path, so install to the same path and use the same signature every time.
# Switching the identity (e.g. Apple Development -> Developer ID) changes the
# signature and resets TCC, so you must re-grant Microphone + Accessibility.
identity="${DEVELOPER_ID_APPLICATION:-}"
[[ -n "$identity" ]] || identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
	identity=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 -o '"Apple Development: [^"]*"' | tr -d '"' || true)
fi
[[ -n "$identity" ]] || identity=-

build_log=$(mktemp)
build_ok=1
swift build -c "$config" --package-path "$here" --scratch-path "$scratch" >"$build_log" 2>&1 || build_ok=0
grep -E "error:|warning:|Build complete" "$build_log" | grep -v "^\[" | grep -v "/checkouts/" || true
[[ "$build_ok" == 1 ]] || {
	echo "build failed, full log: $build_log"
	exit 1
}
rm -f "$build_log"
bin="$scratch/$config/$name"
[[ -x "$bin" ]] || {
	echo "build failed: binary not found"
	exit 1
}
# A newer source mtime (e.g. after a git checkout) does not mean the binary is
# stale: swift build tracks content, not mtime, so an up-to-date rebuild reports
# no compile output. Only fail when a re-check actually reports a compile error.
stale=$(find "$here/Sources" -name '*.swift' -newer "$bin" 2>/dev/null | head -1)
if [[ -n "$stale" ]]; then
	rebuild_log=$(swift build -c "$config" --package-path "$here" --scratch-path "$scratch" 2>&1)
	if echo "$rebuild_log" | grep -q "error:"; then
		echo "build failed: $stale"
		echo "$rebuild_log" | grep -E "error:" | head -20
		exit 1
	fi
	echo "source mtime newer than binary, but content is up to date; continuing"
fi

# Monotonic build number (incremented on every build) used as CFBundleVersion.
build_number_file="$here/.build_number"
if [[ -f "$build_number_file" ]]; then
	build_number=$(cat "$build_number_file")
else
	build_number=1
fi
build_number=$((build_number + 1))
echo "$build_number" >"$build_number_file"
echo "build number: $build_number"

# The bundle is assembled and signed in a staging folder. The installed app is only
# replaced when that worked.
installed_app="$HOME/Applications/$name.app"
staging="$scratch/staging"
app="$staging/$name.app"
rm -rf "$staging"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/$name"
sed -e "s/__BUILD__/$build_number/" "$here/Info.plist.in" >"$app/Contents/Info.plist"
# The icon: render AppIcon.icns (headless CoreGraphics) when the tool exists,
# then bundle it. Skipped if rendering is unavailable, so the build never fails.
if [[ -f "$here/tools/make_icon.sh" ]]; then
	if ! zsh "$here/tools/make_icon.sh" >/dev/null 2>&1; then
		echo "warning: icon generation failed, continuing without a custom icon"
	fi
fi
if [[ -f "$here/tools/AppIcon.icns" ]]; then
	cp "$here/tools/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
fi
# The MLX Metal library (metallib) must be bundled so MLX can load its GPU
# kernels at runtime. MLX searches, in order, for mlx.metallib next to the
# executable and in Resources/. Copy it to both to be safe.
METALLIB=$(find "$scratch/out/Products" -name "default.metallib" -path "*mlx-swift_Cmlx*" 2>/dev/null | head -1)
if [[ -n "$METALLIB" && -f "$METALLIB" ]]; then
	cp "$METALLIB" "$app/Contents/MacOS/mlx.metallib"
	cp "$METALLIB" "$app/Contents/Resources/mlx.metallib"
	echo "bundled MLX metallib from $METALLIB"
else
	echo "build failed: MLX metallib not found, the app could not run the speech model"
	exit 1
fi
xattr -cr "$app"
if [[ "$identity" == "-" ]]; then
	echo "signing ad hoc (no certificate found)"
	codesign --force --deep --sign - "$app"
else
	# A real signature (Developer ID / Apple Development) uses the hardened
	# runtime plus the app's entitlements. See OkWhispr.entitlements.
	echo "signing with: $identity"
	codesign --force --deep --options runtime \
		--entitlements "$here/OkWhispr.entitlements" \
		--sign "$identity" "$app"
fi
codesign --verify --deep --strict "$app"

mkdir -p "$HOME/Applications"
rm -rf "$installed_app"
ditto "$app" "$installed_app"
rm -rf "$staging"
app="$installed_app"
echo "installed $app (signed: $identity)"

# Optional notarization (NOTARIZE=1). Requires a Developer ID certificate and
# APPLE_ID / APPLE_TEAM_ID / APPLE_APP_PASSWORD from .env.signing.
if [[ "${NOTARIZE:-0}" == "1" ]]; then
	if [[ "$identity" == "-" ]]; then
		echo "error: NOTARIZE=1 requires a signing identity (set DEVELOPER_ID_APPLICATION in .env.signing)"
		exit 1
	fi
	: "${APPLE_ID:?NOTARIZE=1 requires APPLE_ID in .env.signing}"
	: "${APPLE_TEAM_ID:?NOTARIZE=1 requires APPLE_TEAM_ID in .env.signing}"
	: "${APPLE_APP_PASSWORD:?NOTARIZE=1 requires APPLE_APP_PASSWORD in .env.signing}"

	zip_path="$scratch/${name}-notarize.zip"
	echo "creating notarization zip..."
	ditto -c -k --keepParent "$app" "$zip_path"
	echo "submitting for notarization..."
	xcrun notarytool submit "$zip_path" \
		--apple-id "$APPLE_ID" \
		--team-id "$APPLE_TEAM_ID" \
		--password "$APPLE_APP_PASSWORD" \
		--wait
	echo "stapling notarization ticket..."
	xcrun stapler staple "$app"
	rm -f "$zip_path"
	echo "notarization complete"
fi

# Optional DMG creation (--dmg). Packages the just-built, signed (and, with
# NOTARIZE=1, notarized) app into a user-friendly disk image for distribution.
# The image ships the app plus an "Applications" symlink for drag-to-install.
if [[ "$dmg" == 1 ]]; then
	dist="$scratch/dist"
	dmg_out="$dist/$name-$build_number.dmg"
	stage="$scratch/dmg-build"
	rm -rf "$stage"; mkdir -p "$stage" "$dist"
	cp -R "$app" "$stage/$name.app"
	ln -s /Applications "$stage/Applications"
	rm -f "$dmg_out"
	echo "creating DMG at $dmg_out"
	# diskutil is the non-deprecated replacement for the hdiutil image-creation
	# path. Source and destination are positional args; we rm the target first so
	# no --overwrite flag is needed.
	diskutil image create from --format UDZO --volname "$name" "$stage" "$dmg_out"
	rm -rf "$stage"
	if [[ "$identity" == "-" ]]; then
		echo "warning: DMG not signed (no certificate found)"
	else
		echo "signing DMG with: $identity"
		# A DMG image is a single file, so sign it plainly with a timestamp;
		# --options runtime / entitlements apply to app bundles, not the image.
		codesign --force --timestamp --sign "$identity" "$dmg_out"
	fi
	if [[ "${NOTARIZE:-0}" == "1" ]]; then
		echo "notarizing DMG..."
		xcrun notarytool submit "$dmg_out" \
			--apple-id "$APPLE_ID" \
			--team-id "$APPLE_TEAM_ID" \
			--password "$APPLE_APP_PASSWORD" \
			--wait
		xcrun stapler staple "$dmg_out"
		echo "DMG notarization complete"
	fi
	echo "created DMG: $dmg_out"
fi

if [[ " $* " == *" --open "* ]]; then
	osascript -e 'tell application "System Events" to set frontApp to name of first process whose frontmost is true' >/dev/null 2>&1 || true
	pkill -x "$name" 2>/dev/null || true
	sleep 0.5
	open "$app"
	# return focus to whatever was frontmost before we launched, so the menu bar
	# item does not steal the user's window
fi
