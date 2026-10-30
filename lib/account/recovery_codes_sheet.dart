import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/form_fields.dart';
import '../ui/sheets.dart';
import '../ui/toast.dart';
import '../ui/tokens.dart';
import 'account_scope.dart';

/// Shows one-time recovery codes in a sheet that neither the barrier, a drag
/// nor the back gesture closes. Its Continue button works once the user
/// confirms they saved the codes. When [identity] ends the sheet closes by
/// itself without showing the codes again. Returns whether the user
/// confirmed. The codes in [codes] are blanked when the sheet closes.
///
/// [keyPrefix] names the codes, the confirmation and the Continue button,
/// such as `auth-recovery-codes`, `auth-recovery-confirm` and `auth-finish`.
Future<bool> showRecoveryCodesSheet(
  BuildContext context, {
  required List<String> codes,
  required String message,
  required AccountIdentity identity,
  String keyPrefix = 'recovery',
  String continueId = 'recovery-continue',
}) async =>
    await showAppSheet<bool>(
      context,
      title: context.strings.recoveryCodes,
      dismissible: false,
      builder: (_) => _RecoveryCodesSheet(
        codes: codes,
        message: message,
        identity: identity,
        keyPrefix: keyPrefix,
        continueId: continueId,
      ),
    ) ??
    false;

class _RecoveryCodesSheet extends StatefulWidget {
  const _RecoveryCodesSheet({
    required this.codes,
    required this.message,
    required this.identity,
    required this.keyPrefix,
    required this.continueId,
  });
  final List<String> codes;
  final String message, keyPrefix, continueId;
  final AccountIdentity identity;

  @override
  State<_RecoveryCodesSheet> createState() => _RecoveryCodesSheetState();
}

class _RecoveryCodesSheetState extends State<_RecoveryCodesSheet> {
  bool _saved = false, _closing = false;

  @override
  void initState() {
    super.initState();
    widget.identity.repository.addListener(_accountChanged);
  }

  @override
  void dispose() {
    widget.identity.repository.removeListener(_accountChanged);
    widget.codes.fillRange(0, widget.codes.length, '');
    super.dispose();
  }

  void _accountChanged() {
    if (widget.identity.valid || _closing || !mounted) return;
    setState(() => _closing = true);
    // The account that owns these codes is gone: drop them now, and close
    // the sheet after this frame, wherever it sits in the stack.
    widget.codes.fillRange(0, widget.codes.length, '');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      if (route.isCurrent) {
        Navigator.of(context).pop(false);
      } else {
        Navigator.of(context).removeRoute(route);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    if (_closing || !widget.identity.valid) return const SizedBox.shrink();
    final prefix = widget.keyPrefix;
    return PopScope(
      canPop: false,
      child: AppSheetPage(
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppCheckRow(
              key: ValueKey('$prefix-confirm'),
              value: _saved,
              label: s.savedCodes,
              onChanged: (value) => setState(() => _saved = value),
            ),
            const SizedBox(height: 8),
            LiquidGlassButton(
              key: ValueKey(widget.continueId),
              id: widget.continueId,
              prominent: true,
              label: s.continueAction,
              onPressed: _saved ? () => Navigator.pop(context, true) : null,
            ),
          ],
        ),
        children: [
          AppSheetHeader(icon: Icons.key_outlined, title: s.recoveryCodes),
          const SizedBox(height: 14),
          Text(
            widget.message,
            style: AppText.rowTitle.copyWith(
              fontWeight: FontWeight.w400,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 16),
          RecoveryCodeList(
            key: ValueKey('$prefix-codes'),
            codes: widget.codes,
            onCopy: () async {
              await Clipboard.setData(
                ClipboardData(text: widget.codes.join('\n')),
              );
              if (context.mounted) showAppToast(context, s.copied);
            },
          ),
        ],
      ),
    );
  }
}

/// Numbered one-time codes on a card, in two columns when they fit, with a
/// copy button below them. The codes stay selectable.
class RecoveryCodeList extends StatelessWidget {
  const RecoveryCodeList({super.key, required this.codes, this.onCopy});
  final List<String> codes;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    // Codes are 32 characters; at 13 one fits a phone-width line.
    final number = appMono.copyWith(fontSize: 12, color: colors.textTertiary);
    final code = appMono.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: colors.textPrimary,
    );
    Widget item(int index) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Text('${index + 1}'.padLeft(2, '0'), style: number),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(codes[index], style: code)),
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Two columns only when a whole code fits in each.
                final painter = TextPainter(
                  text: TextSpan(
                    text: codes.fold<String>(
                      '',
                      (longest, value) =>
                          value.length > longest.length ? value : longest,
                    ),
                    style: code,
                  ),
                  textDirection: TextDirection.ltr,
                  textScaler: MediaQuery.textScalerOf(context),
                  maxLines: 1,
                )..layout();
                final column = painter.width + 40;
                painter.dispose();
                final half = (codes.length + 1) ~/ 2;
                if (constraints.maxWidth < column * 2 + 16 || half == 0) {
                  return Column(
                    children: [for (var i = 0; i < codes.length; i++) item(i)],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        children: [for (var i = 0; i < half; i++) item(i)],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        children: [
                          for (var i = half; i < codes.length; i++) item(i),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          if (onCopy != null) ...[
            Divider(
              height: 20,
              thickness: 1 / MediaQuery.devicePixelRatioOf(context),
              color: colors.separator,
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: LiquidGlassButton(
                icon: Icons.copy_outlined,
                sfSymbol: 'doc.on.doc',
                label: s.copy,
                onPressed: onCopy,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
