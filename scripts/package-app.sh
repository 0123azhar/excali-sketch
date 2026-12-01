#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
mode="${1:-}"
if [[ -n "$mode" && "$mode" != "--native" ]]; then
  printf 'Usage: %s [--native]\n' "$0" >&2
  exit 2
fi

swift_flags=(--cache-path .build/dependency-cache --config-path .build/swift-config
  --security-path .build/swift-security -c release --jobs "${BUILD_JOBS:-6}" --force-resolved-versions)
scratch="${SWIFT_SCRATCH_PATH:-$root/.build/swift-release}"
store="${APP_STORE:-0}"
preflight="${STORE_PREFLIGHT:-0}"
if [[ "$store" == 1 ]]; then
  swift_flags+=(-Xswiftc -DAPP_STORE)
  scratch="$scratch/app-store"
  if [[ "$preflight" != 1 ]]; then
    : "${STORE_TEAM_ID:?Set the Apple Developer team ID}"
    : "${STORE_BUNDLE_ID:?Set the registered Store bundle ID}"
    : "${STORE_PROFILE:?Set the Mac App Store provisioning profile path}"
    : "${STORE_APP_IDENTITY:?Set the Apple Distribution or Mac App Distribution identity}"
    : "${STORE_INSTALLER_IDENTITY:?Set the Mac Installer Distribution identity}"
    [[ -f "$STORE_PROFILE" ]]
    security find-identity -v -p codesigning | grep -F "$STORE_APP_IDENTITY" >/dev/null
    security find-identity -v -p basic | grep -F "$STORE_INSTALLER_IDENTITY" >/dev/null
  fi
fi
node_dir="$root/.build/node-v24.14.0"
case "$(uname -m)" in
  arm64) native=arm64 ;;
  x86_64) native=x64 ;;
  *) printf 'Unsupported build architecture\n' >&2; exit 1 ;;
esac
node_root="$node_dir/node-v24.14.0-darwin-$native"
node="$node_root/bin/node"
npm="$node_root/lib/node_modules/npm/bin/npm-cli.js"

if [[ ! -x "$node" ]] || [[ "$store" != 1 && "$mode" != "--native" && (! -x "$node_dir/node-v24.14.0-darwin-arm64/bin/node" || ! -x "$node_dir/node-v24.14.0-darwin-x64/bin/node") ]]; then
  if [[ "$store" == 1 || "$mode" == "--native" ]]; then scripts/fetch-node.sh --native; else scripts/fetch-node.sh; fi
fi

temporary="${TMPDIR:-/tmp}"
build="$(mktemp -d "${temporary%/}/excalidraw-package.XXXXXX")"
transfer=""
trap 'rm -rf "$build"; if [[ -n "$transfer" ]]; then rm -rf "$transfer"; fi' EXIT
if [[ "$store" == 1 ]]; then
  app="$build/${STORE_APP_NAME:-Excali Sketch}.app"
else
  app="$build/Excalidraw Local.app"
fi
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$build/template"
if [[ "$store" != 1 ]]; then mkdir -p "$contents/Helpers" "$resources/Updater"; fi

templates=(package.json package-lock.json build.mjs check.mjs bootstrap.js editor.jsx editor.css index.html)
for file in "${templates[@]}"; do
  cp "editor/$file" "$build/template/"
done
editor_hash="$(
  for file in "${templates[@]}"; do shasum -a 256 "editor/$file"; done | shasum -a 256 | cut -d ' ' -f 1
)"
editor_cache="${scratch%/app-store}/editor-$editor_hash"
if [[ ! -f "$editor_cache/release.json" ]]; then
  cp -R "$build/template" "$build/editor"
  (
    cd "$build/editor"
    export NPM_CONFIG_USERCONFIG="$build/user-npmrc" NPM_CONFIG_GLOBALCONFIG="$build/global-npmrc"
    "$node" "$npm" ci --ignore-scripts --no-audit --no-fund --no-bin-links \
      --registry=https://registry.npmjs.org --prefer-offline --cache "$root/.build/npm-cache"
    "$node" build.mjs
  )
  mkdir -p "$(dirname "$editor_cache")"
  mv "$build/editor/web" "$editor_cache"
fi
ditto "$editor_cache" "$resources/Editor"
cp packaging/Info.plist "$contents/Info.plist"
if [[ "$store" == 1 ]]; then
  name="${STORE_APP_NAME:-Excali Sketch}"
  bundle="${STORE_BUNDLE_ID:-com.excalidrawlocal.store-preview}"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle" "$contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleName $name" "$contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $name" "$contents/Info.plist"
  if [[ -n "${STORE_VERSION:-}" ]]; then /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $STORE_VERSION" "$contents/Info.plist"; fi
  if [[ -n "${STORE_BUILD:-}" ]]; then /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $STORE_BUILD" "$contents/Info.plist"; fi
  cp packaging/PrivacyInfo.xcprivacy "$resources/PrivacyInfo.xcprivacy"
  cp packaging/store/Privacy.md "$resources/Privacy.md"
  if [[ "$preflight" != 1 ]]; then
    security cms -D -i "$STORE_PROFILE" > "$build/profile.plist"
    app_id=$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$build/profile.plist")
    profile_team=$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$build/profile.plist")
    if [[ "$profile_team" != "$STORE_TEAM_ID" || "${app_id#*.}" != "$bundle" ]]; then
      printf 'Use a Mac App Store profile for team %s and bundle ID %s.\n' "$STORE_TEAM_ID" "$bundle" >&2
      exit 1
    fi
    cp "$STORE_PROFILE" "$contents/embedded.provisionprofile"
    cp packaging/AppStore.entitlements "$build/store.entitlements"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $app_id" "$build/store.entitlements"
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $profile_team" "$build/store.entitlements"
  fi
else
  cp -R "$build/template" "$resources/EditorTemplate"
  node_archive="node-v24.14.0-darwin-$native"
  tar -xzf "$node_dir/$node_archive.tar.gz" -C "$resources/Updater" --strip-components 3 \
    "$node_archive/lib/node_modules/npm"
  cp "$node_root/LICENSE" "$resources/Updater/Node-LICENSE.txt"
fi

# Clang records the absolute cache path in every precompiled module, so a renamed or moved checkout cannot reuse
# another path's modules ("was compiled with module cache path ..."). Key the cache by this checkout's path.
root_key="$(printf '%s' "$root" | shasum | cut -c1-12)"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$root/.build/clang-cache/$root_key}"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift packaging/Icon.swift "$build/AppIcon.iconset"
iconutil -c icns "$build/AppIcon.iconset" -o "$resources/AppIcon.icns"

products=()
if [[ "$store" == 1 ]]; then products=(--product ExcalidrawLocal); fi
if [[ "$mode" == "--native" ]]; then
  swift build ${products[@]+"${products[@]}"} "${swift_flags[@]}" --scratch-path "$scratch/native"
  bin="$(swift build "${swift_flags[@]}" --scratch-path "$scratch/native" --show-bin-path)"
  checkouts="$scratch/native/checkouts"
  cp "$bin/ExcalidrawLocal" "$contents/MacOS/"
  if [[ "$store" != 1 ]]; then
    cp "$bin/excalidraw-mcp" "$contents/Helpers/"
    cp "$node" "$contents/Helpers/excalidraw-node"
  fi
else
  bins=()
  for arch in arm64 x86_64; do
    swift build ${products[@]+"${products[@]}"} "${swift_flags[@]}" --scratch-path "$scratch/$arch" --triple "$arch-apple-macosx14.0"
    bins+=("$(swift build "${swift_flags[@]}" --scratch-path "$scratch/$arch" --triple "$arch-apple-macosx14.0" --show-bin-path)")
  done
  lipo -create "${bins[0]}/ExcalidrawLocal" "${bins[1]}/ExcalidrawLocal" -output "$contents/MacOS/ExcalidrawLocal"
  chmod +x "$contents/MacOS/ExcalidrawLocal"
  if [[ "$store" != 1 ]]; then
    lipo -create "${bins[0]}/excalidraw-mcp" "${bins[1]}/excalidraw-mcp" -output "$contents/Helpers/excalidraw-mcp"
    lipo -create "$node_dir/node-v24.14.0-darwin-arm64/bin/node" "$node_dir/node-v24.14.0-darwin-x64/bin/node" \
      -output "$contents/Helpers/excalidraw-node"
    chmod +x "$contents/MacOS/ExcalidrawLocal" "$contents/Helpers/"excalidraw-{mcp,node}
  fi
  checkouts="$scratch/arm64/checkouts"
fi

# Back-deployed Swift features can link a compatibility dylib from Xcode.
# Copy it into the bundle and replace the build machine's search path before signing.
main="$contents/MacOS/ExcalidrawLocal"
swift_executables=("$main")
if [[ "$store" != 1 ]]; then swift_executables+=("$contents/Helpers/excalidraw-mcp"); fi
swift_scan=()
for executable in "${swift_executables[@]}"; do swift_scan+=(--scan-executable "$executable"); done
swift_runtime="$(
  otool -l "$main" | sed -nE 's/^[[:space:]]*path (.*\/lib\/swift(-[^\/]+)?\/macosx) \(offset [0-9]+\)$/\1/p' | sort -u
)"
frameworks="$contents/Frameworks"
if [[ -n "$swift_runtime" ]] && otool -L "${swift_executables[@]}" | grep '@rpath/libswift' >/dev/null; then
  mkdir -p "$frameworks"
  xcrun swift-stdlib-tool --copy --platform macosx --source-libraries "$swift_runtime" \
    "${swift_scan[@]}" --destination "$frameworks"
  for executable in "${swift_executables[@]}"; do
    if otool -l "$executable" | grep -F "path $swift_runtime (offset" >/dev/null; then
      install_name_tool -rpath "$swift_runtime" '@loader_path/../Frameworks' "$executable"
    fi
  done
fi

mkdir -p "$resources/SwiftLicenses"
for checkout in "$checkouts"/*; do
  for license in "$checkout"/LICENSE* "$checkout"/NOTICE*; do
    if [[ -f "$license" ]]; then
      cp "$license" "$resources/SwiftLicenses/$(basename "$checkout")-$(basename "$license")"
    fi
  done
done

identity="${SIGN_IDENTITY:--}"
if [[ "$store" == 1 ]]; then identity="${STORE_APP_IDENTITY:--}"; fi
sign_options=(--force --sign "$identity")
if [[ "$identity" != "-" && "$store" != 1 ]]; then sign_options+=(--options runtime --timestamp); fi
for library in "$frameworks"/*.dylib; do
  [[ -f "$library" ]] || continue
  # The app uses arm64 and x86_64. Some Xcode compatibility libraries also
  # carry an arm64e slice built against an SDK that App Store validation rejects.
  if [[ "$store" == 1 ]] && lipo -archs "$library" | grep -qw arm64e; then
    lipo -remove arm64e "$library" -output "$library.filtered"
    mv "$library.filtered" "$library"
  fi
  codesign "${sign_options[@]}" "$library"
done
if [[ "$store" == 1 ]]; then
  # App Store processing rejects quarantine attributes in the packaged app.
  find "$app" -xattrname com.apple.quarantine -exec xattr -s -d com.apple.quarantine {} +
  entitlements="$build/store.entitlements"
  if [[ "$preflight" == 1 ]]; then entitlements="packaging/AppStore.entitlements"; fi
  codesign "${sign_options[@]}" --entitlements "$entitlements" "$app"
  codesign --verify --deep --strict "$app"
  output="$root/dist/app-store"
  mkdir -p "$output"
  if [[ "$preflight" == 1 ]]; then
    ditto -c -k --keepParent "$app" "$output/Store QA.zip"
    printf '%s\n' "$output/Store QA.zip"
  else
    productbuild --component "$app" /Applications --sign "$STORE_INSTALLER_IDENTITY" "$build/Store.pkg"
    pkgutil --check-signature "$build/Store.pkg"
    mv "$build/Store.pkg" "$output/Store.pkg"
    printf '%s\n' "$output/Store.pkg"
  fi
  exit 0
fi
codesign "${sign_options[@]}" --entitlements packaging/Updater.entitlements \
  "$contents/Helpers/excalidraw-node"
codesign "${sign_options[@]}" "$contents/Helpers/excalidraw-mcp"
codesign "${sign_options[@]}" "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$root/dist"
transfer="$(mktemp -d "$root/dist/.package.XXXXXX")"
destination="$root/dist/Excalidraw Local.app"
ditto "$app" "$transfer/Excalidraw Local.app"
codesign --verify --deep --strict "$transfer/Excalidraw Local.app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$transfer/Excalidraw Local.zip"
if [[ -e "$destination" ]]; then mv "$destination" "$transfer/previous.app"; fi
if ! mv "$transfer/Excalidraw Local.app" "$destination"; then
  if [[ -e "$transfer/previous.app" ]]; then mv "$transfer/previous.app" "$destination"; fi
  exit 1
fi
mv "$transfer/Excalidraw Local.zip" "$root/dist/Excalidraw Local.zip"
printf '%s\n' "$destination" "$root/dist/Excalidraw Local.zip"
