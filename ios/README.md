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
flutter pub get
flutter run --flavor dev --dart-define=AGENTKIB_DEV=true -d <simulator-id>
flutter run --flavor prod --dart-define=AGENTKIB_DEV=false -d <simulator-id>
```

For local validation, create a dedicated simulator instead of using another project's active device. With Flutter 3.41.9 and Xcode 27, a generic `flutter build ios --simulator` can misread the combined `arm64 x86_64` architecture list. A device-targeted `flutter run --debug --no-resident -d <simulator-id>` successfully builds only the selected simulator architecture. No global toolchain or cached Flutter source patch is required.

Physical-device acceptance remains necessary for camera/photo selection, LAN permission denial/recovery, Keychain persistence and real browser OAuth return. Simulator compilation alone does not validate those flows.
