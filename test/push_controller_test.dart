import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/push/push_controller.dart';
import 'package:agentkib_remote/push/push_diagnostic.dart';
import 'package:agentkib_remote/push/push_platform.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9_AsrhtHHw';
const _computer = '0123456789abcdef0123456789abcdef';
const _registration = '11111111-1111-4111-8111-111111111111';

class FakePlatform implements PushPlatform {
  PushDeviceState state_ = const PushDeviceState(
    permission: 'granted',
    environment: 'production',
    bundleId: 'ai.agentkib.remote',
    publicKey: _key,
    reportKey: 'r',
    alertToken: 'aa',
    activityStartToken: 'bb',
    liveActivitiesSupported: true,
    liveActivitiesEnabled: true,
  );
  final calls = <String>[];
  final events_ = StreamController<PushEvent>.broadcast();
  PushOpen? launchOpen;
  final approvals = <PushApprovalAction>[];
  final finished = <(String, bool)>[];
  String afterPrompt = 'granted';

  @override
  Future<PushDeviceState?> state() async => state_;
  @override
  Future<bool> requestPermission() async {
    calls.add('requestPermission');
    state_ = PushDeviceState(
      permission: afterPrompt,
      environment: state_.environment,
      bundleId: state_.bundleId,
      publicKey: state_.publicKey,
      reportKey: state_.reportKey,
      alertToken: afterPrompt == 'granted' ? 'aa' : null,
      activityStartToken: state_.activityStartToken,
      liveActivitiesSupported: state_.liveActivitiesSupported,
      liveActivitiesEnabled: state_.liveActivitiesEnabled,
      activityDetailsV2: state_.activityDetailsV2,
    );
    return afterPrompt == 'granted';
  }

  @override
  Future<void> configureReporter({
    required Uri apiOrigin,
    required String registration,
  }) async => calls.add('configureReporter ${apiOrigin.origin} $registration');
  @override
  Future<void> signedOut() async => calls.add('signedOut');
  @override
  Future<void> setVisible({String? device, String? sessionId}) async {}
  @override
  Future<PushOpen?> takeOpen() async {
    final open = launchOpen;
    launchOpen = null;
    return open;
  }

  @override
  Future<PushApprovalAction?> takeApproval() async =>
      approvals.isEmpty ? null : approvals.removeAt(0);

  @override
  Future<void> finishApproval(String deliveryId, {required bool open}) async =>
      finished.add((deliveryId, open));

  @override
  Stream<PushEvent> get events => events_.stream;
}

Access _access({
  Object? push = const {'version': 1, 'subscribed': false},
  String pairing = 'phone',
}) => Access.fromJson({
  'status': 'approved',
  'csrfToken': 'csrf',
  'bootId': 'boot',
  'protocolVersion': 2,
  'experimentalEnabled': true,
  'device': {'id': pairing, 'name': 'Phone', 'send': true, 'approve': true},
  'accountLogin': {
    'required': true,
    'proofVersion': 1,
    'deviceId': _computer,
    'challenge': 'c' * 43,
    'bound': true,
    'accountId': 'owner',
  },
  'push': ?push,
});

PushDeviceState _tokens({
  String? alert,
  String? start,
  bool pending = false,
  bool liveEnabled = true,
  bool details = false,
}) => PushDeviceState(
  permission: 'granted',
  environment: 'production',
  bundleId: 'ai.agentkib.remote',
  publicKey: _key,
  reportKey: 'r',
  alertToken: alert,
  activityStartToken: start,
  activityStartTokenPending: pending,
  liveActivitiesSupported: true,
  liveActivitiesEnabled: liveEnabled,
  activityDetailsV2: details,
);

class Harness {
  Harness({String? account = 'owner'}) : accountId = account {
    controller = PushController(
      platform: platform,
      preferences: preferences,
      apiOrigin: Uri.parse('https://api.example.test'),
      accountId: () => accountId,
      accountSessionGeneration: () => session,
      relayStartTokenPresent: () async {
        relayChecks++;
        return await readRelay?.call() ?? false;
      },
      register: (registration) async {
        registered.add(registration);
        if (registerResponse case final response?) {
          registerResponse = null;
          registerStarted?.complete();
          return response.future;
        }
        if (registerFailure != null) throw registerFailure!;
        return _registration;
      },
      unregister: () async {
        unregistered++;
        if (unregisterFailure != null) throw unregisterFailure!;
      },
      computer: () => connected,
      approve: (action) async {
        submitted.add(action);
        if (approvalFailure != null) throw approvalFailure!;
        return ControlResult.fromJson({'accepted': true});
      },
      now: () => clock,
    );
  }

  final platform = FakePlatform();
  final preferences = Preferences(loadStore: SharedPreferences.getInstance);
  late final PushController controller;
  String? accountId;
  int session = 0, relayChecks = 0;
  Future<bool> Function()? readRelay;
  ApiException? subscriptionFailure;
  final registered = <PushRegistration>[];
  int unregistered = 0;
  Object? registerFailure, unregisterFailure;
  Completer<void>? registerStarted;
  Completer<String>? registerResponse;
  final subscriptions = <String>[];
  final approvalSubscriptions = <bool?>[];
  final activityDetailSubscriptions = <bool>[];
  final submitted = <PushApprovalAction>[];
  ApiException? approvalFailure;
  DateTime clock = DateTime(2026, 11, 12, 10);
  PushComputer? connected;

  PushComputer computer({
    Access? access,
    String address = 'https://$_computer.control.remote.agentkib.com',
  }) => PushComputer(
    address: address,
    access: access ?? _access(),
    subscribe:
        ({
          required String publicKey,
          required String ref,
          required bool alerts,
          required bool liveActivity,
          bool? approvalActions,
          bool activityDetailsV2 = false,
        }) async {
          subscriptions.add('subscribe $publicKey $ref $alerts $liveActivity');
          approvalSubscriptions.add(approvalActions);
          activityDetailSubscriptions.add(activityDetailsV2);
          if (subscriptionFailure case final failure?) throw failure;
        },
    unsubscribe: () async => subscriptions.add('unsubscribe'),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'renegotiates activity details when the host or phone changes',
    () async {
      final h = Harness();
      addTearDown(h.controller.dispose);
      await h.preferences.initialize();
      await h.preferences.update(pushLiveActivity: true);
      h.platform.state_ = _tokens(start: 'bb', details: true);
      h.connected = h.computer();
      await h.controller.start();
      expect(h.activityDetailSubscriptions, [false]);

      h.connected = h.computer(
        access: _access(
          push: {
            'version': 1,
            'subscribed': true,
            'activityEnvelopeVersion': 2,
          },
        ),
      );
      await h.controller.sync();
      await h.controller.sync();
      expect(h.activityDetailSubscriptions, [false, true]);

      // The old registration is replaced, so this phone receives counts again.
      h.platform.state_ = _tokens(start: 'bb');
      await h.controller.sync();
      expect(h.activityDetailSubscriptions, [false, true, false]);

      h.platform.state_ = _tokens(alert: 'aa', start: 'bb', details: true);
      await h.preferences.update(pushLiveActivity: false);
      await h.controller.sync();
      expect(h.activityDetailSubscriptions, [false, true, false, false]);
      expect(h.subscriptions.last, 'subscribe $_key $_computer true false');
    },
  );

  test(
    'diagnostics checks the relay only on demand and records both hops',
    () async {
      final h = Harness();
      addTearDown(h.controller.dispose);
      h.connected = h.computer();
      h.subscriptionFailure = const ApiException(
        'stale_state',
        statusCode: 409,
      );
      await h.preferences.initialize();
      await h.preferences.update(pushLiveActivity: true);
      await h.controller.sync();
      expect(h.relayChecks, 0);
      final snapshot = (await h.controller.collectDiagnostics())!;
      expect(h.relayChecks, 1);
      expect(snapshot.startTokenOnPhone, isTrue);
      expect(snapshot.relayStartToken?.outcome, PushDiagnosticOutcome.absent);
      expect(snapshot.registration?.outcome, PushDiagnosticOutcome.accepted);
      expect(snapshot.registration?.at, h.clock);
      expect(snapshot.registration?.liveActivity, isTrue);
      expect(
        snapshot.computerSubscription?.outcome,
        PushDiagnosticOutcome.failed,
      );
      expect(snapshot.computerSubscription?.httpStatus, 409);

      h.subscriptionFailure = null;
      h.clock = h.clock.add(const Duration(minutes: 5));
      await h.controller.sync();
      final recovered = (await h.controller.collectDiagnostics())!;
      expect(
        recovered.computerSubscription?.outcome,
        PushDiagnosticOutcome.accepted,
      );
      expect(recovered.computerSubscription?.at, h.clock);

      h.readRelay = () async =>
          throw const AccountException('not_found', status: 404);
      final oldRelay = (await h.controller.collectDiagnostics())!;
      expect(
        oldRelay.relayStartToken?.outcome,
        PushDiagnosticOutcome.unavailable,
      );
      expect(oldRelay.relayStartToken?.httpStatus, 404);
    },
  );

  test(
    'diagnostics discards a relay read crossing an account session change',
    () async {
      final h = Harness();
      addTearDown(h.controller.dispose);
      await h.preferences.initialize();
      await h.controller.sync();
      final pending = Completer<bool>();
      h.readRelay = () => pending.future;
      final collection = h.controller.collectDiagnostics();
      expect(h.relayChecks, 1);
      h.session++;
      pending.complete(true);
      expect(await collection, isNull);
    },
  );

  test(
    'only subscribes to approval actions when iOS and the host offer them',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      h.platform.state_ = const PushDeviceState(
        permission: 'granted',
        environment: 'production',
        bundleId: 'ai.agentkib.remote',
        publicKey: _key,
        approvalActions: true,
      );
      h.connected = h.computer();
      await h.controller.start();
      expect(h.approvalSubscriptions, [null]);
      h.connected = h.computer(
        access: _access(
          push: {'version': 1, 'subscribed': true, 'approvalActionsVersion': 1},
        ),
      );
      await h.controller.sync();
      expect(h.approvalSubscriptions, [null, true]);
      h.connected = h.computer(
        access: _access(
          pairing: 'phone-2',
          push: {
            'version': 1,
            'subscribed': false,
            'approvalActionsVersion': 1,
          },
        ),
      );
      await h.controller.sync();
      expect(h.approvalSubscriptions, [null, true, true]);
      h.connected = h.computer(
        access: _access(
          pairing: 'phone-2',
          push: {'version': 1, 'subscribed': true, 'approvalActionsVersion': 1},
        ),
      );
      await h.preferences.update(pushAlerts: false);
      await h.controller.sync();
      expect(h.subscriptions.last, 'unsubscribe');
    },
  );

  test(
    'cold-start notification action handles success and receipt-only fallback',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      PushApprovalAction action(String deliveryId) =>
          PushApprovalAction.tryParse({
            'deliveryId': deliveryId,
            'device': _computer,
            'ref': _computer,
            'sessionId': 'session',
            'turnId': 'turn',
            'approvalId': 17,
            'interactionRuntimeBootId': 'runtime',
            'expectedRevision': 1,
            'requestId': '12345678-1234-8123-8123-123456789012',
            'bootId': 'boot',
            'interactionDecisionId': 'allow_once',
            'pushActionToken': "a.${'b' * 43}",
            'expiresAt': DateTime.now().millisecondsSinceEpoch + 60000,
          })!;
      final first = action('11111111-1111-4111-8111-111111111111');
      h.platform.approvals.add(first);
      await h.controller.start();
      await Future<void>.delayed(Duration.zero);
      expect(h.submitted, [first]);
      expect(h.platform.finished, [(first.deliveryId, false)]);

      final next = action('22222222-2222-4222-8222-222222222222');
      h.approvalFailure = const ApiException(
        'duplicate_request',
        controlOutcome: 'unknown',
      );
      h.platform.approvals.add(next);
      h.platform.events_.add(const PushApprovalPending());
      await Future<void>.delayed(Duration.zero);
      expect(h.submitted, [first, next]);
      expect(h.platform.finished.last, (next.deliveryId, true));
    },
  );

  test(
    "registers the phone's tokens once and subscribes on the connected computer",
    () async {
      final h = Harness();
      await h.preferences.initialize();
      await h.controller.start();
      expect(h.registered, hasLength(1));
      final registration = h.registered.single;
      expect(
        (
          registration.environment,
          registration.bundleId,
          registration.alertToken,
          registration.activityStartToken,
          registration.reportKey,
        ),
        ('production', 'ai.agentkib.remote', 'aa', 'bb', 'r'),
      );
      expect(h.platform.calls, [
        'configureReporter https://api.example.test $_registration',
      ]);
      expect(h.subscriptions, isEmpty);

      h.connected = h.computer();
      await h.controller.sync();
      await h.controller.sync();
      expect(h.subscriptions, ['subscribe $_key $_computer true true']);
      // Nothing changed: no new registration.
      expect(h.registered, hasLength(1));

      // A new device token is registered again.
      h.platform.state_ = PushDeviceState(
        permission: 'granted',
        environment: 'production',
        bundleId: 'ai.agentkib.remote',
        publicKey: _key,
        reportKey: 'r',
        alertToken: 'cc',
        activityStartToken: 'bb',
        liveActivitiesSupported: true,
        liveActivitiesEnabled: true,
      );
      h.platform.events_.add(const PushTokensChanged());
      await pumpEventQueue();
      await h.controller.sync();
      expect(h.registered.map((value) => value.alertToken), ['aa', 'cc']);
      h.controller.dispose();
    },
  );

  test('follows the preferences on the relay and on the computer', () async {
    final h = Harness();
    await h.preferences.initialize();
    h.connected = h.computer();
    await h.controller.start();
    await h.preferences.update(pushLiveActivity: false);
    await h.controller.sync();
    expect(h.registered.last.activityStartToken, isNull);
    expect(h.subscriptions.last, 'subscribe $_key $_computer true false');

    await h.preferences.update(pushAlerts: false);
    h.connected = h.computer(
      access: _access(
        push: const {
          'version': 1,
          'subscribed': true,
          'alerts': true,
          'liveActivity': false,
        },
      ),
    );
    await h.controller.sync();
    expect(h.unregistered, 1);
    expect(h.subscriptions.last, 'unsubscribe');
    h.controller.dispose();
  });

  test('asks iOS once, when a computer that can notify is connected', () async {
    final h = Harness();
    await h.preferences.initialize();
    h.platform.state_ = const PushDeviceState(
      permission: 'undetermined',
      environment: 'production',
      bundleId: 'ai.agentkib.remote',
      publicKey: _key,
      reportKey: 'r',
    );
    h.platform.afterPrompt = 'denied';
    await h.controller.start();
    expect(h.platform.calls, isEmpty);
    // A computer without notifications does not prompt either.
    h.connected = h.computer(access: _access(push: null));
    await h.controller.sync();
    expect(h.platform.calls, isEmpty);

    h.connected = h.computer();
    await h.controller.sync();
    await h.controller.sync();
    expect(h.platform.calls, ['requestPermission']);
    // Denied, and no Live Activities on this phone: nothing is asked for.
    expect(h.registered, isEmpty);
    expect(h.subscriptions, isEmpty);
    expect(h.controller.device?.permission, 'denied');
    h.controller.dispose();
  });

  test(
    'waits for tokens iOS has not handed over yet, without unregistering',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      h.platform.state_ = const PushDeviceState(
        permission: 'granted',
        environment: 'production',
        bundleId: 'ai.agentkib.remote',
        publicKey: _key,
        reportKey: 'r',
      );
      await h.controller.start();
      expect(h.unregistered, 0);
      expect(h.registered, isEmpty);
      h.platform.state_ = const PushDeviceState(
        permission: 'granted',
        environment: 'production',
        bundleId: 'ai.agentkib.remote',
        publicKey: _key,
        reportKey: 'r',
        alertToken: 'aa',
      );
      h.platform.events_.add(const PushTokensChanged());
      await pumpEventQueue();
      await h.controller.sync();
      expect(h.registered.single.alertToken, 'aa');
      expect(h.unregistered, 0);
      h.controller.dispose();
    },
  );

  test(
    'registers a newly issued start token after the earlier POST fails',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      final firstResponse = Completer<String>();
      h.registerStarted = Completer<void>();
      h.registerResponse = firstResponse;
      final start = h.controller.start();
      await h.registerStarted!.future;
      h.platform.state_ = const PushDeviceState(
        permission: 'granted',
        environment: 'production',
        bundleId: 'ai.agentkib.remote',
        publicKey: _key,
        reportKey: 'r',
        alertToken: 'aa',
        activityStartToken: 'cc',
        liveActivitiesSupported: true,
        liveActivitiesEnabled: true,
      );
      h.platform.events_.add(const PushTokensChanged());
      await pumpEventQueue();
      firstResponse.completeError(
        const AccountException('push_unavailable', status: 503),
      );
      await start;
      expect(h.registered.map((value) => value.activityStartToken), [
        'bb',
        'cc',
      ]);
      expect(h.registered.last.alertToken, 'aa');
      expect(h.controller.error, isNull);
      await h.controller.sync();
      expect(h.registered, hasLength(2));
      h.controller.dispose();
    },
  );

  group('a cold start holds the registration while the start token is '
      'pending', () {
    for (final (name, settled, expected) in [
      (
        'the stream delivers after three seconds',
        _tokens(alert: 'aa', start: 'bb'),
        ('aa', 'bb'),
      ),
      (
        'no stream, the synchronous value after five seconds',
        _tokens(alert: 'aa', start: 'cc'),
        ('aa', 'cc'),
      ),
      (
        'no stream and no synchronous value after five seconds',
        _tokens(alert: 'aa'),
        ('aa', null),
      ),
    ]) {
      test(name, () async {
        final h = Harness();
        await h.preferences.initialize();
        h.platform.state_ = _tokens(alert: 'aa', pending: true);
        h.connected = h.computer();
        await h.controller.start();
        await h.controller.sync();
        expect(h.registered, isEmpty);
        expect(h.unregistered, 0);
        expect(h.controller.error, isNull);
        expect(h.controller.registrationConfirmed, isFalse);
        // Waiting is not a failure: the subscription still follows.
        expect(h.subscriptions, hasLength(1));

        h.clock = h.clock.add(const Duration(seconds: 5));
        h.platform.state_ = settled;
        h.platform.events_.add(const PushTokensChanged());
        await pumpEventQueue();
        await h.controller.sync();
        expect(
          h.registered.map(
            (value) => (value.alertToken, value.activityStartToken),
          ),
          [expected],
        );
        expect(h.controller.registrationConfirmed, isTrue);
        h.controller.dispose();
      });
    }

    test('an app taken away while waiting registers nothing', () async {
      final h = Harness();
      await h.preferences.initialize();
      h.platform.state_ = _tokens(alert: 'aa', pending: true);
      await h.controller.start();
      h.controller.dispose();
      h.platform.state_ = _tokens(alert: 'aa', start: 'bb');
      h.platform.events_.add(const PushTokensChanged());
      await pumpEventQueue();
      await h.controller.sync();
      expect(h.registered, isEmpty);
    });

    test('without Live Activities there is nothing to wait for', () async {
      // iOS before 17.2 and older builds do not report the field.
      expect(
        PushDeviceState.fromMap({
          'permission': 'granted',
          'environment': 'production',
          'bundleId': 'ai.agentkib.remote',
        })!.activityStartTokenPending,
        isFalse,
      );
      final h = Harness();
      await h.preferences.initialize();
      await h.preferences.update(pushLiveActivity: false);
      h.platform.state_ = _tokens(alert: 'aa', pending: true);
      await h.controller.start();
      expect(
        h.registered.map(
          (value) => (value.alertToken, value.activityStartToken),
        ),
        [('aa', null)],
      );

      final off = Harness();
      await off.preferences.initialize();
      off.platform.state_ = _tokens(
        alert: 'aa',
        pending: true,
        liveEnabled: false,
      );
      await off.controller.start();
      expect(off.registered.single.alertToken, 'aa');
      h.controller.dispose();
      off.controller.dispose();
    });
  });

  test('a start token issued while the alert-only registration is in flight '
      'is registered after it, whichever way the first one ends', () async {
    for (final firstSucceeds in [true, false]) {
      final h = Harness();
      await h.preferences.initialize();
      h.platform.state_ = _tokens(alert: 'aa');
      final firstResponse = Completer<String>();
      h.registerStarted = Completer<void>();
      h.registerResponse = firstResponse;
      final start = h.controller.start();
      await h.registerStarted!.future;
      expect(h.controller.registrationConfirmed, isFalse);
      h.platform.state_ = _tokens(alert: 'aa', start: 'bb');
      h.platform.events_.add(const PushTokensChanged());
      await pumpEventQueue();
      if (firstSucceeds) {
        firstResponse.complete(_registration);
      } else {
        firstResponse.completeError(
          const AccountException('push_unavailable', status: 503),
        );
      }
      await start;
      expect(
        h.registered.map(
          (value) => (value.alertToken, value.activityStartToken),
        ),
        [('aa', null), ('aa', 'bb')],
        reason: 'first succeeds: $firstSucceeds',
      );
      expect(h.controller.registrationConfirmed, isTrue);
      expect(h.controller.error, isNull);
      await h.controller.sync();
      expect(h.registered, hasLength(2));
      h.controller.dispose();
    }
  });

  test('returning after six hours without a relay confirmation registers the '
      'same tokens again, and not before', () async {
    final h = Harness();
    await h.preferences.initialize();
    await h.controller.start();
    expect(h.registered, hasLength(1));
    h.clock = h.clock.add(const Duration(hours: 5, minutes: 59));
    await h.controller.sync();
    h.connected = h.computer();
    await h.controller.sync();
    expect(h.registered, hasLength(1));

    h.clock = h.clock.add(const Duration(minutes: 1));
    await h.controller.sync();
    expect(h.registered, hasLength(2));
    expect(
      (h.registered.last.alertToken, h.registered.last.activityStartToken),
      ('aa', 'bb'),
    );
    expect(h.controller.registrationConfirmed, isTrue);
    // The new confirmation starts the next six hours.
    h.clock = h.clock.add(const Duration(hours: 1));
    await h.controller.sync();
    expect(h.registered, hasLength(2));
    h.controller.dispose();
  });

  test(
    'a refused renewal is not repeated on every return to the foreground',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      await h.controller.start();
      expect(h.controller.registrationConfirmed, isTrue);
      h.clock = h.clock.add(PushController.reconfirmAfter);
      h.registerFailure = const AccountException('push_rejected', status: 400);
      await h.controller.sync();
      expect(h.registered, hasLength(2));
      expect(h.controller.registrationConfirmed, isFalse);
      for (var minute = 1; minute < 5; minute++) {
        h.clock = h.clock.add(const Duration(minutes: 1));
        await h.controller.sync();
      }
      expect(h.registered, hasLength(2));
      expect((h.controller.error as AccountException).code, 'push_rejected');

      h.clock = h.clock.add(const Duration(minutes: 1));
      h.registerFailure = null;
      await h.controller.sync();
      expect(h.registered, hasLength(3));
      expect(h.controller.registrationConfirmed, isTrue);
      expect(h.controller.error, isNull);
      h.controller.dispose();
    },
  );

  test(
    'a refusal waits five minutes instead of repeating on every change',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      h.registerFailure = const AccountException(
        'push_unavailable',
        status: 503,
      );
      await h.controller.start();
      await h.controller.sync();
      expect(h.registered, hasLength(1));
      expect((h.controller.error as AccountException).code, 'push_unavailable');
      h.clock = h.clock.add(const Duration(minutes: 6));
      h.registerFailure = null;
      await h.controller.sync();
      expect(h.registered, hasLength(2));
      expect(h.controller.error, isNull);
      h.controller.dispose();
    },
  );

  test('a relay without notifications is asked again a day later', () async {
    final h = Harness();
    await h.preferences.initialize();
    h.registerFailure = const AccountException('not_found', status: 404);
    await h.controller.start();
    h.clock = h.clock.add(const Duration(hours: 6));
    await h.controller.sync();
    expect(h.registered, hasLength(1));
    expect((h.controller.error as AccountException).status, 404);
    h.clock = h.clock.add(const Duration(hours: 19));
    h.registerFailure = null;
    await h.controller.sync();
    expect(h.registered, hasLength(2));
    expect(h.controller.error, isNull);
    h.controller.dispose();
  });

  test(
    'signing out or into another account clears what the phone reported',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      h.connected = h.computer();
      await h.controller.start();
      expect(h.subscriptions, hasLength(1));
      h.accountId = 'another';
      await h.controller.sync();
      expect(h.platform.calls, contains('signedOut'));
      // The new account registers and subscribes again.
      expect(h.registered, hasLength(2));
      expect(h.subscriptions, hasLength(2));
      h.accountId = null;
      h.platform.calls.clear();
      await h.controller.sync();
      expect(h.platform.calls, ['signedOut']);
      h.controller.dispose();
    },
  );

  test(
    'a tapped notification reaches the app, also one that launched it',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      final opened = <(String?, String?)>[];
      h.controller.onOpen = (open) => opened.add((open.device, open.sessionId));
      h.platform.launchOpen = const PushOpen(
        device: _computer,
        sessionId: 's1',
      );
      await h.controller.start();
      h.platform.events_.add(const PushOpened(PushOpen(device: _computer)));
      await pumpEventQueue();
      expect(opened, [(_computer, 's1'), (_computer, null)]);
      h.controller.dispose();
    },
  );

  test(
    'an older relay without notifications has nothing to unregister',
    () async {
      final h = Harness();
      await h.preferences.initialize();
      await h.preferences.update(pushAlerts: false, pushLiveActivity: false);
      h.unregisterFailure = const AccountException('not_found', status: 404);
      await h.controller.start();
      expect(h.unregistered, 1);
      expect(h.controller.error, isNull);
      await h.controller.sync();
      expect(h.unregistered, 1);
      h.controller.dispose();
    },
  );
}
