# Mac App Store release

The Store build includes a pinned Excalidraw editor and a sandboxed native server. Update the pinned editor package and commit its new lockfile before shipping a Store update. The Store bundle serves MCP over authenticated loopback HTTP while the app is running. Direct distribution uses the separate ZIP build with its own updater and stdio helper.

## Signing and packaging

Select the azarga team (`8R55FSSWM3`) in Xcode under **Settings → Accounts**. The macOS App Store Connect record is **Excali Sketch** with bundle ID `com.azarga.sketchrelay`. Install the Apple Distribution or Mac App Distribution identity and the Mac Installer Distribution identity with their private keys. Download a Mac App Store provisioning profile for that bundle ID and app signing certificate.

Set these environment values for the build.

| Variable | Value |
| --- | --- |
| `STORE_TEAM_ID` | Apple Developer team `8R55FSSWM3` |
| `STORE_APP_NAME` | Excali Sketch |
| `STORE_BUNDLE_ID` | `com.azarga.sketchrelay` |
| `STORE_PROFILE` | Path to the Mac App Store provisioning profile |
| `STORE_APP_IDENTITY` | App signing identity name or fingerprint |
| `STORE_INSTALLER_IDENTITY` | Mac Installer Distribution identity name or fingerprint |
| `STORE_VERSION` and `STORE_BUILD` | Optional overrides for the marketing version and build number in `packaging/Info.plist` |

Run `APP_STORE=1 ./scripts/package-app.sh` to build the universal, signed installer at `dist/app-store/Store.pkg`. Upload the installer with Transporter while signed into the correct team. The build includes the privacy policy and support contact in the Help menu. In App Store Connect, supply public privacy and support URLs before submitting the listing. Wait for processing, complete App Privacy and the remaining listing fields, attach store screenshots and the processed build, then submit for review.

Run `APP_STORE=1 STORE_PREFLIGHT=1 ./scripts/package-app.sh` to produce an ad-hoc signed sandbox QA ZIP. Use the preview bundle only for local verification.

Apple references include [distribution packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution), [provisioning profiles](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile), and [App Privacy](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/).
