import '../core/strings.dart';
import 'conversation_controller.dart';

extension ComposerText on AppLocalizations {
  /// Why the composer can or cannot send right now.
  String composerStatus(ComposerAvailability status) => switch (status) {
    ComposerAvailability.ended => ended,
    ComposerAvailability.verifying => verifying,
    ComposerAvailability.loading => loading,
    ComposerAvailability.reconnecting => reconnecting,
    ComposerAvailability.readOnlyProtocol => readOnlyProtocol,
    ComposerAvailability.readOnlyHost => readOnlyHost,
    ComposerAvailability.readOnlyPermission => readOnlyPermission,
    ComposerAvailability.submitting => submitting,
    ComposerAvailability.resolving => resolving,
    ComposerAvailability.uploading => composerUploading,
    ComposerAvailability.invalidAttachments => invalidAttachments,
    ComposerAvailability.compacting => compacting,
    ComposerAvailability.awaitingApproval => composerAwaitingApproval,
    ComposerAvailability.awaitingAnswer => composerAwaitingAnswer,
    ComposerAvailability.running => composerRunning,
    ComposerAvailability.unavailable => unavailable,
    ComposerAvailability.ready => ready,
  };
}
