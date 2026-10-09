# Android host

- Minimum API 26. `dev` and `prod` are flavors in the `environment` dimension.
- `prod`: `com.agentkib.mobile`, callback `com.agentkib.mobile://auth/callback`.
- `dev`: `com.agentkib.mobile.dev`, callback `com.agentkib.mobile.dev://auth/callback`.
- The `flutter_web_auth_2` callback activity matches the flavor's scheme, host `auth`, and exact path `/callback`.
- Camera is optional hardware and requested at runtime for scanning/capture. System photo selection grants access to chosen images; broad storage/media permissions are not requested.
- Backups and transfer of app storage are disabled, avoiding encrypted preferences being restored without their Android Keystore key.
- Dynamic RFC1918 CIDRs cannot be expressed by Android Network Security Config. The base transport permits cleartext for user-confirmed LAN connections and explicitly forbids it for `agentkib.com` and subdomains. The actual private IPv4/explicit-port allowlist and redirect rejection are enforced by the Dart client. The operating system configuration is **not** a CIDR firewall.
- Distribution signing is not configured. Debug builds use the normal local debug identity; release builds do not silently use it.
- Launcher resources use the existing AgentKib desktop `apps/desktop/resources/assets/app-icon-source.png` and `agentkib-icon-mark.png`. The adaptive icon places the existing mark inside Android's central safe circle with a white background; no new brand artwork is generated.

From the repository root:

```sh
flutter pub get
flutter run --flavor dev --dart-define=AGENTKIB_DEV=true -d <emulator-id>
flutter build apk --debug --flavor prod --dart-define=AGENTKIB_DEV=false
```

Use an AgentKib-specific AVD for acceptance. Verify camera denial/recovery, selected-photo access, browser OAuth callback, app restart with secure storage, and LAN connect/disconnect on a physical device before release.
