<p align="center">
  <img src="assets/app/app_icon.png" width="96" alt="AgentKib icon" />
</p>

<h1 align="center">AgentKib Remote</h1>

<p align="center"><strong>The open-source iOS and Android companion app for <a href="https://github.com/starroyhq/agentkib">AgentKib</a>.</strong></p>

<p align="center">
  <a href="https://github.com/starroyhq/agentkib"><strong>AgentKib Desktop</strong></a> ·
  <a href="https://agentkib.com">Website</a> ·
  <a href="docs/README.md">Docs</a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

AgentKib Remote connects your phone to your own [AgentKib](https://github.com/starroyhq/agentkib) desktop computer so you can follow coding conversations, answer approvals and questions, inspect files and diffs, and control supported agents from iOS or Android.

<p align="center">
  <img src="docs/assets/remote-home.png" width="250" alt="AgentKib Remote Home showing pending command approval and question cards" />
  &nbsp;&nbsp;
  <img src="docs/assets/remote-session.png" width="250" alt="AgentKib Remote live conversation with inline approval actions" />
  &nbsp;&nbsp;
  <img src="docs/assets/remote-diff.png" width="250" alt="AgentKib Remote unified Git diff viewer" />
</p>

## What you can do

- **Follow tasks from your phone.** See pending approvals, questions, running turns, and recent completions across your paired computers. Read-state syncs with desktop and paired Web.
- **Act on approvals, questions, and queues.** Review approval details and risk context, reply to questions, send follow-ups, edit or reorder queued items, and stop or continue turns where the host grants control.
- **Inspect files, artifacts, and diffs.** Browse referenced conversation artifacts, authorized project files, and Git diffs (with expandable context lines), plus sandboxed static previews.
- **Stay informed on iOS.** Receive encrypted push alerts, act on supported approvals from lock-screen notifications, and track running work in iOS Live Activities and the Dynamic Island.
- **Connect directly or through relay.** Pair over trusted local Wi-Fi (automatic LAN HTTPS routing or explicit LAN HTTP) without an account, or use the official relay with the same AgentKib account on both devices.
- **Built for mobile ergonomics.** Supports English, Simplified Chinese, Traditional Chinese, and Japanese; system light/dark themes; reduced transparency and reduced motion; and native iOS 26+ liquid glass navigation with clean fallbacks on older iOS and Android.

## Requirements

- **Host:** A running [AgentKib](https://github.com/starroyhq/agentkib) desktop instance with Remote Access enabled.
- **Platforms:** iOS 16+ and Android API 26+.
- **Toolchain (for source builds):** Flutter **3.41.9** / Dart **3.11.5**.

## Build from source

The Glass UI layer is consumed from pub.dev as `flutter_adaptive_liquid_glass` (`^0.10.0`, exact version and archive SHA-256 pinned in `pubspec.lock`). Standard builds do not require any sibling repositories or private credentials.

```sh
flutter pub get --enforce-lockfile
(cd packages/agentkib_client && dart pub get --enforce-lockfile)
flutter analyze
flutter test
dart run tool/build_metadata.dart --environment dev \
  --extra-defines tool/beta/compile-only-defines.json \
  --output build/metadata/dev.json
flutter run --flavor dev --dart-define-from-file=build/metadata/dev.json \
  -t lib/main.dart -d <device-id>
```

- **App identities:** `dev` builds use `ai.agentkib.remote.dev`; `prod` builds use `ai.agentkib.remote`. Local storage and Keychain namespaces are isolated per flavor. See [Remote Client Identity](docs/REMOTE_IDENTITY.md).
- **Compile-only defines:** `tool/beta/compile-only-defines.json` configures loopback HTTPS origins suitable for compilation, UI inspection, and standalone/LAN pairing with an open-source AgentKib desktop host without running an account service.
- **Clean metadata requirement:** `tool/build_metadata.dart` requires a clean Git working tree and no `pubspec_overrides.yaml`. Never mix `dev` and `prod` flavors with mismatched metadata environments.
- **Platform guides:** See [ios/README.md](ios/README.md) and [android/README.md](android/README.md) for Xcode signing, flavors, simulators, and emulator commands.

## Repository structure

- `lib/account/` — Native account login, registration, TOTP / recovery codes, serial token refresh, and session management.
- `lib/hosts/` — Per-computer credentials, pairing, host directory, switching, and revocation.
- `lib/conversations/` — Paginated transcripts, live SSE updates, reliable controls, approvals, questions, queues, and Project Agent views.
- `lib/files/`, `lib/history/` — Host-issued artifact references, file/diff previews, and history search.
- `lib/l10n/` — Four-locale ARB strings (`app_en.arb` template; generated `AppLocalizations` is recreated on `pub get`, `run`, `build`, and `test`).
- `packages/agentkib_client/` — Pure Dart HTTP + SSE client, protocol v2 stream reducer, paginated history merge, and durable control receipts. See [packages/agentkib_client/README.md](packages/agentkib_client/README.md).

## Testing and verification

```sh
flutter analyze
flutter test
(cd packages/agentkib_client && dart analyze && dart test)
flutter build apk --debug --flavor dev \
  --dart-define-from-file=build/metadata/dev.json -t lib/main.dart
```

Real desktop-host integration tests can run locally against an open-source [`agentkib`](https://github.com/starroyhq/agentkib) checkout using synthetic fixtures (no real model calls or credentials):

```sh
(cd packages/agentkib_client && AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/real_service_test.dart)
```

> Note: The official cloud relay / account service lives in a separate private repository and is not required to build, test, or contribute to AgentKib Remote. Maintainer-only end-to-end account integration steps are documented in [docs/BETA_LOCAL.md](docs/BETA_LOCAL.md).

## Control safety and privacy

- **No silent replay:** Mutations include `requestId`, `bootId`, and expected `revision`. If a response is lost after dispatch, the action is kept as pending and reconciled via host receipts rather than automatically re-sent.
- **Host-enforced capabilities:** Actions are offered only when the paired computer advertises the required permission and protocol capability. Older hosts remain readable without guessing unsupported controls.
- **Separated credentials:** Account tokens and per-computer pairing credentials are stored separately in OS secure storage; account tokens are never forwarded to paired computers or preview origins. Disconnecting the app does not stop running work on your computer.
- **No secrets in repo:** This repository contains no production keys, signing certificates, or real conversation data.

## Documentation and help

- [Documentation index](docs/README.md) (mostly in Chinese)
- [AgentKib Desktop](https://github.com/starroyhq/agentkib) · [Phone access guide](https://github.com/starroyhq/agentkib/blob/main/docs/remote/phone-access.md)
- [Contributing](CONTRIBUTING.md) · [Report an issue](https://github.com/starroyhq/agentkib-remote/issues) · [Report a security issue privately](SECURITY.md)

AgentKib Remote is open source under the [Apache License 2.0](LICENSE). See [assets/agents/NOTICE.txt](assets/agents/NOTICE.txt) for third-party agent icon notices.
