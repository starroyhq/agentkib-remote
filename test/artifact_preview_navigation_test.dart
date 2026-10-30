import 'package:agentkib_remote/files/artifact_preview_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() {
  final wrapper = Uri.parse('http://127.0.0.1:9999/synthetic/view');
  final document = Uri.parse(
    'http://127.0.0.1:9999/synthetic/resources/index.html',
  );
  bool failed(WebResourceError error) => isArtifactPreviewLoadFailure(
    error,
    wrapperUrl: wrapper,
    documentUrl: document,
  );

  test('CSP-blocked nested entry preserves its loaded parent', () {
    expect(
      failed(
        WebResourceError(
          errorCode: -1,
          errorType: WebResourceErrorType.unknown,
          description: 'net::ERR_BLOCKED_BY_CSP',
          isForMainFrame: false,
          url: document.toString(),
        ),
      ),
      isFalse,
    );
  });

  test('entry network failure and main-frame policy failure remain fatal', () {
    for (final isMain in [false, true]) {
      expect(
        failed(
          WebResourceError(
            errorCode: -6,
            errorType: WebResourceErrorType.connect,
            description: 'net::ERR_CONNECTION_REFUSED',
            isForMainFrame: isMain,
            url: document.toString(),
          ),
        ),
        isTrue,
      );
    }
    expect(
      failed(
        WebResourceError(
          errorCode: -1,
          errorType: WebResourceErrorType.unknown,
          description: 'net::ERR_BLOCKED_BY_CSP',
          isForMainFrame: true,
          url: wrapper.toString(),
        ),
      ),
      isTrue,
    );
  });

  test('policy description alone cannot suppress an entry error', () {
    for (final error in [
      WebResourceError(
        errorCode: -6,
        errorType: WebResourceErrorType.connect,
        description: 'net::ERR_BLOCKED_BY_CSP',
        isForMainFrame: false,
        url: document.toString(),
      ),
      WebResourceError(
        errorCode: -1,
        errorType: WebResourceErrorType.unknown,
        description: 'net::ERR_BLOCKED_BY_CLIENT',
        isForMainFrame: false,
        url: document.toString(),
      ),
      WebResourceError(
        errorCode: -1,
        errorType: WebResourceErrorType.unknown,
        description: 'net::ERR_BLOCKED_BY_CSP',
        url: document.toString(),
      ),
    ]) {
      expect(failed(error), isTrue);
    }
  });

  test('wrapper failures with unknown frame identity remain visible', () {
    expect(
      failed(
        WebResourceError(
          errorCode: -1004,
          errorType: WebResourceErrorType.connect,
          description: 'Connection refused',
          url: wrapper.toString(),
        ),
      ),
      isTrue,
    );
  });
}
