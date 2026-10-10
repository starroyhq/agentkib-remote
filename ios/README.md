# iOS host

- Minimum iOS 16.0. The `dev` and `prod` schemes each provide Debug, Profile and Release configurations.
- `prod`: `com.agentkib.mobile`, callback `com.agentkib.mobile://auth/callback`.
- `dev`: `com.agentkib.mobile.dev`, callback `com.agentkib.mobile.dev://auth/callback`.
- URL schemes and Keychain access groups follow the selected bundle identifier. `FlutterDeepLinkingEnabled` is disabled because `flutter_web_auth_2` owns the authentication callback.
- Camera, selected photo and local network usage descriptions are in `Runner/Info.plist`. No background mode, Bonjour discovery or multicast entitlement is enabled.
- ATS keeps arbitrary loads disabled. RFC1918 CIDR exceptions support explicit LAN HTTP on iOS 17+; iOS 16 permits numeric IP connections by default. Dart still enforces private IPv4 addresses, explicit ports, confirmation and no redirects. See [Apple ATS exceptions](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsexceptiondomains).
- No development team or distribution signing identity is stored. Choose an authorized team locally for physical device or distribution builds.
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

Build metadata requires a clean checkout and no `pubspec_overrides.yaml`. The compile-only development definitions use explicit loopback HTTPS origins; they do not start an account service. For real local authentication, follow [the isolated environment guide](../docs/BETA_LOCAL.md), replace `--extra-defines` with that run's `build-defines.json`, and regenerate metadata before rebuilding. The system authentication browser must also trust that run's CA. Production metadata excludes test definitions; production mobile login still requires the backend adaptation to be deployed separately.

For local validation, create a dedicated simulator instead of using another project's active device. With Flutter 3.41.9 and Xcode 27, a generic `flutter build ios --simulator` can misread the combined `arm64 x86_64` architecture list. The device-targeted commands above build only the selected simulator architecture; add `--debug --no-resident` for a one-time launch. The generic simulator build procedure is recorded in [Mobile beta](../docs/MOBILE_BETA.md). No global toolchain or cached Flutter source patch is required.

Physical-device acceptance remains necessary for camera/photo selection, LAN permission denial/recovery, Keychain persistence and real browser OAuth return. Simulator compilation alone does not validate those flows.
