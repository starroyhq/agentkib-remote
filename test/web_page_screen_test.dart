import 'package:agentkib_remote/conversations/conversation_screen.dart'
    show SafeMarkdown;
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/web_page_links.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// The test verifies the requested mode before a native plugin can fall back.
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

/// Taps the link labelled [label] in the rendered Markdown.
void _tapLink(WidgetTester tester, String label) {
  final roots = <InlineSpan>[
    for (final text in tester.widgetList<RichText>(find.byType(RichText)))
      text.text,
    for (final text in tester.widgetList<SelectableText>(
      find.byType(SelectableText),
    ))
      ?text.textSpan,
  ];
  for (final root in roots) {
    TapGestureRecognizer? link;
    root.visitChildren((span) {
      if (span is TextSpan &&
          span.text == label &&
          span.recognizer is TapGestureRecognizer) {
        link = span.recognizer! as TapGestureRecognizer;
        return false;
      }
      return true;
    });
    if (link case final link?) {
      link.onTap!();
      return;
    }
  }
  fail('No link "$label"');
}

class _Browser extends UrlLauncherPlatform {
  final opens = <(String, PreferredLaunchMode)>[];
  bool supported = true;
  bool panelOpens = true, externalOpens = true;
  String? panelError;
  bool externalThrows = false;

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> supportsMode(PreferredLaunchMode mode) async => supported;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opens.add((url, options.mode));
    final panel = options.mode == PreferredLaunchMode.inAppBrowserView;
    final error = panel
        ? panelError
        : (externalThrows ? 'ACTIVITY_NOT_FOUND' : null);
    if (error != null) {
      throw PlatformException(code: error);
    }
    return panel ? panelOpens : externalOpens;
  }
}

void main() {
  late _Browser browser;

  setUp(() {
    final previous = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = browser = _Browser();
    addTearDown(() => UrlLauncherPlatform.instance = previous);
  });

  Future<void> markdown(WidgetTester tester, String text) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(body: SafeMarkdown(text)),
    ),
  );

  testWidgets('web and LAN links open the system browser panel', (
    tester,
  ) async {
    await markdown(
      tester,
      '[Public](https://example.test/docs) '
      '[LAN](http://192.168.1.10:5173/) '
      '[Credentials](https://user@example.test/docs) '
      '[Other scheme](mailto:someone@example.test)',
    );
    for (final label in ['Public', 'LAN', 'Credentials', 'Other scheme']) {
      _tapLink(tester, label);
      await tester.pump();
    }
    expect(browser.opens, [
      ('https://example.test/docs', PreferredLaunchMode.inAppBrowserView),
      ('http://192.168.1.10:5173/', PreferredLaunchMode.inAppBrowserView),
    ]);
  });

  const publicUrl = 'https://example.test/docs';
  const external = (publicUrl, PreferredLaunchMode.externalApplication);
  const panel = (publicUrl, PreferredLaunchMode.inAppBrowserView);
  final android = TargetPlatformVariant.only(TargetPlatform.android);
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('opens externally when the system panel is unsupported', (
    tester,
  ) async {
    browser.supported = false;
    await markdown(tester, '[Public]($publicUrl)');
    _tapLink(tester, 'Public');
    await tester.pump();
    expect(browser.opens, [external]);
    expect(find.text('The page could not be opened'), findsNothing);
  }, variant: android);

  testWidgets(
    'opens externally when Android cannot start the supported panel',
    (tester) async {
      browser.panelError = 'ACTIVITY_NOT_FOUND';
      await markdown(tester, '[Public]($publicUrl)');
      _tapLink(tester, 'Public');
      await tester.pump();
      expect(browser.opens, [panel, external]);
      expect(find.text('The page could not be opened'), findsNothing);
    },
    variant: android,
  );

  testWidgets(
    'closing the Safari panel before the first load stays in the app',
    (tester) async {
      browser.panelOpens = false;
      await markdown(tester, '[Public]($publicUrl)');
      _tapLink(tester, 'Public');
      await tester.pump();
      expect(browser.opens, [panel]);
      expect(find.text('The page could not be opened'), findsNothing);
    },
    variant: ios,
  );

  testWidgets(
    'keeps the browser panel when the first load fails',
    (tester) async {
      browser.panelError = 'Error';
      await markdown(tester, '[Public]($publicUrl)');
      _tapLink(tester, 'Public');
      await tester.pump();
      expect(browser.opens, [panel]);
      expect(find.text('The page could not be opened'), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  for (final (platform, code) in [
    (TargetPlatform.iOS, 'no_ui_available'),
    (TargetPlatform.iOS, 'argument_error'),
    (TargetPlatform.android, 'NO_ACTIVITY'),
  ]) {
    testWidgets(
      'shows a notice when the browser panel cannot be presented ($code)',
      (tester) async {
        browser.panelError = code;
        await markdown(tester, '[Public]($publicUrl)');
        _tapLink(tester, 'Public');
        await tester.pump();
        expect(browser.opens, [panel]);
        expect(find.text('The page could not be opened'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  for (final throws in [false, true]) {
    testWidgets(
      'shows a notice after external launch fails (throws: $throws)',
      (tester) async {
        browser.supported = false;
        browser.externalOpens = false;
        browser.externalThrows = throws;
        await markdown(tester, '[Public]($publicUrl)');
        _tapLink(tester, 'Public');
        await tester.pump();
        expect(browser.opens, [external]);
        expect(find.text('The page could not be opened'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
      variant: android,
    );
  }

  testWidgets('the selection menu copies the full loopback address', (
    tester,
  ) async {
    final clipboard = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await markdown(tester, 'Open [dev server](http://localhost:5173/docs).');
    final selection = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    selection.userUpdateTextEditingValue(
      selection.textEditingValue.copyWith(
        selection: const TextSelection(baseOffset: 5, extentOffset: 8),
      ),
      SelectionChangedCause.longPress,
    );
    selection.showToolbar();
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Copy link'));
    await tester.pump();

    expect(clipboard, ['http://localhost:5173/docs']);
    expect(browser.opens, isEmpty);
    expect(find.text('The page could not be opened'), findsNothing);
  });

  test("addresses on the computer itself are told apart", () {
    for (final address in [
      'http://localhost:5173/',
      'http://LOCALHOST:3000',
      'http://app.localhost:8080',
      'http://127.0.0.1:8000/docs',
      'http://127.1.2.3',
      'http://0.0.0.0:3000',
      'http://[::1]:4000/',
    ]) {
      expect(isComputerLoopback(Uri.parse(address)), isTrue, reason: address);
    }
    for (final address in [
      'https://example.com',
      // Addresses on the local network open from a phone on it.
      'http://192.168.1.10:5173/',
      'http://10.0.0.2:3000',
      'https://localhost.example.com',
    ]) {
      expect(isComputerLoopback(Uri.parse(address)), isFalse, reason: address);
    }
  });

  testWidgets(
    "a link to the computer's own address says why it does not open",
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: const Scaffold(
            body: SafeMarkdown(
              'Open [the dev server](http://localhost:5173/) to check it',
            ),
          ),
        ),
      );
      _tapLink(tester, 'the dev server');
      await tester.pump();
      expect(find.text('The page could not be opened'), findsOneWidget);
      expect(browser.opens, isEmpty);
      // Let the notice go away.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
