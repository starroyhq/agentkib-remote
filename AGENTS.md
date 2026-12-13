# AgentKib Remote (Flutter)

Use Simplified Chinese for collaboration. Preserve existing work. App implementation lives in `lib`; the platform-independent protocol lives in `packages/agentkib_client`. Glass UI uses the published pub.dev package `flutter_adaptive_liquid_glass` (public types prefixed `LiquidGlass`), with its version and archive SHA-256 pinned by `pubspec.lock`. Its code is maintained by a separate task. Do not modify the sibling package; optional local overrides must not be used for delivery verification. Keep credentials, real conversations, signing keys and production configuration out of Git and logs.

Run `flutter analyze`, `flutter test`, and affected package tests. Validate protocol changes against synthetic fixtures from the source AgentKib Web client. Unknown control outcomes must never trigger automatic replay. Account and per-host identities are separate. All capability gates come from the host.

Only the Flutter repository may be committed and pushed under the current task authorization. Backend/account-web changes stay local. Do not deploy, publish packages, or upload store builds.
