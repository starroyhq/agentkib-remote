# Implementation tracker

Reference: agentkib `11db45587`; agentkib-backend `b07ec13`.

## Delivery gates

- [x] Flutter infrastructure, platform configuration and CI configuration
- [x] Independent adaptive Liquid Glass package and example
- [x] Mobile account authorization and all account security workflows
- [x] Per-host pairing, catalog, history, SSE and recovery
- [x] Reliable control, approvals, questions and managed ownership
- [x] Advanced controls, queues, goals and organization
- [x] Uploads, resources, previews, diff, search and references
- [x] Four-language UI, adaptive appearance and platform interaction implementation
- [x] Contract/unit/widget tests and three simulator integration runs
- [x] Android dev/prod debug builds and iOS arm64 simulator application build
- [x] Independent review, fixes and reproducible acceptance documentation

Checked features do not imply production deployment or physical-device acceptance. Backend changes must be deployed separately before mobile account login works against production.

## Current iteration

`codex/flutter-app` contains the full application, separate protocol/glass packages and platform configuration. Independent reviews found and fixed identity races, request/receipt recovery, download error handling, the all-workspace file entry and managed execution reconciliation. A local real backend integration now exercises the Dart account client; a separate real host integration covers pairing, SSE, dispatch and revocation with a synthetic runtime.

Current validation: root unit/widget suite **129 passed**, client package **62 passed**, glass package **26 passed**, real account service **1 passed**, real host **1 passed**. Android API35, iOS 27 and iOS 18.6 synthetic integration each passed, including an assertion that all 100 streamed increments reach the UI. Final iOS native checks covered light/dark appearance, native tabs, continuous action capsules, Chinese button titles, separate action hit targets and popup hiding/restoration. The standalone glass example was built and exercised on iOS 27. The fallback was subsequently refined using the adjacent yuandian components, checked in the actual iOS18.6 app in both themes, and rerun through Android integration. Detailed evidence and device-only boundaries are in [acceptance](acceptance/2026-10-10-local.md).

The UI follows the supplied iOS ChatGPT light/dark references, with original AgentKib identity and functions. Production remains unchanged. Backend/account-web changes remain local and require a separate reviewed deployment.

The glass package is maintained in the independent repository `https://github.com/starroyhq/flutter-adaptive-liquid-glass`. The App now consumes `flutter_adaptive_liquid_glass: ^0.1.1` from pub.dev and uses `LiquidGlass` public types. The committed lockfile pins the package version and archive SHA-256; CI does not depend on a component Git checkout or repository credentials. Local path overrides are optional and ignored. Component changes are handled by the separate liquid-glass task; Mobile only integrates published versions.

The delivery branch is `codex/flutter-app`; CI configuration builds Android debug APKs and an iOS simulator App. Physical-device input, system-browser authentication, camera/picker/share, signing and production activation remain explicit external acceptance steps, not implicitly checked by the implementation gates above.
