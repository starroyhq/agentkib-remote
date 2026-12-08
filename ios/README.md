# iOS host

- Minimum iOS 16.0. The `dev` and `prod` schemes each provide Debug, Profile and Release configurations.
- `prod`: `ai.agentkib.remote`; native password authentication uses `agentkib-remote-ios` / `agentkib-remote-android`.
- `dev`: `ai.agentkib.remote.dev`; development client IDs add `-dev` and require the backend development switch.
- Keychain access groups follow the selected bundle identifier. Account login, registration and recovery are Flutter-native; authentication URL schemes are no longer registered.
- Camera, selected photo and local network usage descriptions are in `Runner/Info.plist`. No background mode, Bonjour discovery or multicast entitlement is enabled.
- Notifications ([details](../docs/PUSH.md)): `Runner.entitlements` adds `aps-environment` and a separate `<bundle>.push` keychain group. The `NotificationService` extension decrypts alerts, and the `LiveActivity` extension reads the same group to decrypt optional activity details. Include the group on both extension profiles for each flavor. The Live Activity shows a computer's sessions on the Lock Screen and in the Dynamic Island on iOS 16.2 or later. Computers can start an activity by push on iOS 17.2 or later. Live Activities show counts if the matching key or details are unavailable. The widgets App Group stores only the paired-computer count. Both extensions take their base settings from `Extensions/dev.xcconfig` or `Extensions/prod.xcconfig` and are embedded before Thin Binary. Code shared by the targets is in `Shared/`.
- ATS keeps arbitrary loads disabled. RFC1918 CIDR exceptions support explicit LAN HTTP on iOS 17+; iOS 16 permits numeric IP connections by default. Dart still enforces private IPv4 addresses, explicit ports, confirmation and no redirects. See [Apple ATS exceptions](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsexceptiondomains).
- Automatic LAN routing uses HTTPS with the original host's SNI and certificate validation, not the legacy LAN HTTP mode. The exact `127.0.0.1` ATS exception serves the per-preview HTML/SVG content bridge only. See [LAN routing and validation](../docs/LAN_DIRECT.md).
- No development team or distribution signing identity is stored. For local signing, copy `Flutter/Signing.local.xcconfig.example` to ignored `Flutter/Signing.local.xcconfig` and fill in your authorized `DEVELOPMENT_TEAM`. All Runner configurations include this optional file. Do not commit the local file or hard-code version/build numbers in the Xcode project; the App version comes from `pubspec.yaml`.
- Permission explanations are localized in English, Simplified Chinese, Traditional Chinese and Japanese. App icons are resized from the existing AgentKib desktop `apps/desktop/resources/assets/app-icon-source.png`, flattened on white without alpha; the brand is unchanged.

From the repository root:

```sh
flutter pub get --enforce-lockfile
dart run tool/build_metadata.dart --environment dev \
  --extra-defines tool/beta/compile-only-defines.json \
  --output build/metadata/dev.json
flutter run --flavor dev --dart-define-from-file=build/metadata/dev.json \
  -t lib/main.dart -d <simulator-id>

dart run tool/build_metadata.dart --environment prod \
  --output build/metadata/prod.json
flutter run --flavor prod --dart-define-from-file=build/metadata/prod.json \
  -t lib/main.dart -d <simulator-id>
```

Build metadata requires a clean checkout and no `pubspec_overrides.yaml`. The compile-only development definitions use explicit loopback HTTPS origins; they do not start an account service. For real local authentication, follow [the isolated environment guide](../docs/BETA_LOCAL.md), replace `--extra-defines` with that run's `build-defines.json`, and regenerate metadata before rebuilding. Production metadata excludes test definitions; production remote login requires the matching remote client allowlist on the backend.

For a resident, hot-reloadable session on an authorized physical device, use the explicit device-debug entry:

```sh
dart run tool/build_metadata.dart --environment dev --device-debug \
  --output .dart_tool/device-debug/defines.json
flutter run --debug --flavor dev --no-pub \
  --dart-define-from-file=.dart_tool/device-debug/defines.json \
  -t lib/main.dart -d <physical-device-id>
```

This installs `ai.agentkib.remote.dev` with separate app storage and Keychain, while explicitly selecting the official production account services and their production mobile client identity. It is accepted only in Debug with the dev flavor; custom account origins and test certificates are rejected. It does not enable development clients on the production backend. Source changes are expected during the session, so metadata records its base commit and initial dirty state, and reports the running source SHA as `unknown`. Normal dev/prod verification builds still require a clean checkout. Do not use device-debug definitions for archives or distribution.

For local validation, create a dedicated simulator instead of using another project's active device. With Flutter 3.41.9 and Xcode 27, a generic `flutter build ios --simulator` can misread the combined `arm64 x86_64` architecture list. The device-targeted commands above build only the selected simulator architecture; add `--debug --no-resident` for a one-time launch. The generic simulator build procedure is recorded in [Historical beta record](../docs/MOBILE_BETA.md). No global toolchain or cached Flutter source patch is required.

Physical-device acceptance remains necessary for camera/photo selection, LAN permission denial/recovery, Keychain persistence and native account forms and recovery. Simulator compilation alone does not validate those flows.

For the focused composer/accessory rendering regression, use a dedicated iOS 26+ simulator:

```sh
GLASS_APP_FLOW_OUTPUT=/tmp/agentkib-composer-popups flutter drive --debug \
  --flavor dev --no-pub --driver=integration_test/glass_app_flow_driver.dart \
  --target=integration_test/composer_popup_native_test.dart -d <dedicated-simulator-id>
```

The fixture uses the real composer and accessory presenters with synthetic data, an actual system keyboard and native glass on the source page. It checks focus, editor identity and non-overlap, and exports light/dark UIKit screenshots before, during and after attachment/model popups. It invokes the attachment button's callback directly to probe rendering; physical button gestures and the user's installed App still require device acceptance. No account or host connection is used.

For App Store signing, review materials and internal testing, see the [iOS 1.0 release checklist](../docs/APP_STORE_1_0.md).

## Archive debug symbols

Device archives run **Collect Native Asset Symbols** after Flutter embeds its frameworks. Flutter 3.41.9 does not collect native-asset dSYMs, including the transitive `objective_c` library. This phase generates them while the build hook's object files still exist, then places them in Xcode's dSYM output directory for inclusion in the archive. It does not change signed application binaries, dependencies or the global Flutter installation.

Before distributing an archive, verify its main executable and embedded frameworks:

```sh
dart tool/ios_archive_symbols.dart verify --archive '/path/to/AgentKib.xcarchive'
```

Native dSYMs must match every architecture and UUID, contain debug information and line tables, and pass DWARF verification. Flutter's AOT `App.framework.dSYM` can instead contain a symbol table without native DWARF sections; that format is checked separately. A missing or invalid native dSYM fails the archive phase rather than silently producing incomplete symbols.

To add already generated symbols to an existing archive, pass `--symbols-dir '/path/to/symbols'` to `verify`. Only matching, valid symbols are copied; existing mismatched bundles are not overwritten. Keep the archive and its symbols together. Regenerating a library with a different UUID cannot repair an older build, and `dsymutil` needs the original matching object files. Never substitute an empty dSYM or rewrite a UUID to suppress an upload warning.

Changes to a local archive do not upload symbols to App Store Connect. Distribution and any upload remain separate actions.
