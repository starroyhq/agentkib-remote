import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/common.dart';
import 'host_content_scope.dart';

extension ContentText on AppLocalizations {
  /// The kind of a history search record.
  String historyKind(String kind) => switch (kind) {
    'user' => user,
    'assistant' => assistant,
    'tool-input' => toolInput,
    'tool-output' => toolOutput,
    _ => kind,
  };
}

/// Refreshing a read never replays a file export or a session action whose
/// outcome is unknown.
bool fileReadUnknown(Object error) =>
    error is ApiException &&
    (error.outcomeUnknown ||
        const {
          'outcome_unknown',
          'outcome_unconfirmed',
          'network_unknown',
          'response_unknown',
        }.contains(error.code));

Widget fileAccessState(BuildContext context, HostContentScope scope) =>
    scope.fileReadDenied
    ? EmptyState(
        key: const ValueKey('file-read-denied'),
        icon: Icons.lock_outline,
        message: context.strings.filesNotAllowed,
      )
    : const HostChangedState();
