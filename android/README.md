# Android host

- Minimum API 26. `dev` and `prod` are flavors in the `environment` dimension.
- `prod`: `com.agentkib.mobile`; native password authentication uses `agentkib-mobile-ios` / `agentkib-mobile-android`.
- `dev`: `com.agentkib.mobile.dev`; development client IDs add `-dev` and require the backend development switch.
- Account login, registration and recovery are Flutter-native. No authentication browser callback activity is registered.
- Camera is optional hardware and requested at runtime for scanning/capture. System photo selection grants access to chosen images; broad storage/media permissions are not requested.
- Backups and transfer of app storage are disabled, avoiding encrypted preferences being restored without their Android Keystore key.
- Dynamic RFC1918 CIDRs cannot be expressed by Android Network Security Config. The base transport permits cleartext for user-confirmed LAN connections and explicitly forbids it for `agentkib.com` and subdomains. The actual private IPv4/explicit-port allowlist and redirect rejection are enforced by the Dart client. The operating system configuration is **not** a CIDR firewall.
- Distribution signing is not configured. Debug builds use the normal local debug identity; release builds do not silently use it.
- Launcher resources use the existing AgentKib desktop `apps/desktop/resources/assets/app-icon-source.png` and `agentkib-icon-mark.png`. The adaptive icon places the existing mark inside Android's central safe circle with a white background; no new brand artwork is generated.

From the repository root:

```sh
flutter pub get --enforce-lockfile
dart run tool/build_metadata.dart --environment dev \
  --extra-defines tool/beta/compile-only-defines.json \
  --output build/metadata/dev.json
flutter run --flavor dev --dart-define-from-file=build/metadata/dev.json \
  -t lib/main.dart -d <emulator-id>

dart run tool/build_metadata.dart --environment prod \
  --output build/metadata/prod.json
flutter build apk --debug --flavor prod \
  --dart-define-from-file=build/metadata/prod.json -t lib/main.dart
```

Build metadata requires a clean checkout and no `pubspec_overrides.yaml`. The compile-only development definitions use explicit loopback HTTPS origins; they do not start an account service. For real local authentication, follow [the isolated environment guide](../docs/BETA_LOCAL.md), use an address reachable from the emulator or device, replace `--extra-defines` with that run's `build-defines.json`, and regenerate metadata before rebuilding. Production metadata excludes test definitions; production mobile login still requires the backend adaptation to be deployed separately.

Use an AgentKib-specific AVD for acceptance. Verify camera denial/recovery, selected-photo access, native account forms and recovery, app restart with secure storage, and LAN connect/disconnect on a physical device before release.
