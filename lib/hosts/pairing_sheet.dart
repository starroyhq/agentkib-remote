import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'host_repository.dart';

/// Pairs the current computer in one sheet that follows its state: the
/// pairing code and this device's name, then the verification number while
/// the computer decides. The sheet closes itself once the computer approves,
/// or when the current computer changes or disconnects. Returns whether the
/// computer approved while the sheet was open.
Future<bool> showPairingSheet(
  BuildContext context, {
  required HostRepository host,
  required Future<void> Function(String code, String name) onPair,
  required VoidCallback onCancel,
  required VoidCallback onCancelPairing,
}) async =>
    await showAppSheet<bool>(
      context,
      title: context.strings.pair,
      builder: (_) => _PairingSheet(
        host: host,
        onPair: onPair,
        onCancel: onCancel,
        onCancelPairing: onCancelPairing,
      ),
    ) ??
    false;

class _PairingSheet extends StatefulWidget {
  const _PairingSheet({
    required this.host,
    required this.onPair,
    required this.onCancel,
    required this.onCancelPairing,
  });
  final HostRepository host;
  final Future<void> Function(String code, String name) onPair;
  final VoidCallback onCancel, onCancelPairing;

  @override
  State<_PairingSheet> createState() => _PairingSheetState();
}

class _PairingSheetState extends State<_PairingSheet> {
  late final int generation = widget.host.generation;
  late final String? address = widget.host.current?.address;
  bool closed = false;

  @override
  void initState() {
    super.initState();
    widget.host.addListener(_changed);
  }

  @override
  void dispose() {
    widget.host.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (closed || !mounted) return;
    final host = widget.host;
    if (host.generation != generation ||
        host.current == null ||
        host.current!.address != address ||
        host.access?.approved == true) {
      _close(host.access?.approved == true && host.generation == generation);
      return;
    }
    setState(() {});
  }

  void _close(bool approved) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    closed = true;
    final navigator = Navigator.of(context);
    navigator.popUntil((value) => identical(value, route));
    if (route.isActive) navigator.pop(approved);
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host, computer = host.current;
    if (computer == null) return const SizedBox.shrink();
    if (host.access?.status == 'pending') {
      return _WaitingApproval(
        host: host,
        onCancel: () {
          widget.onCancelPairing();
        },
      );
    }
    return _PairForm(
      host: host,
      onPair: widget.onPair,
      onCancel: () {
        closed = true;
        Navigator.pop(context, false);
        widget.onCancel();
      },
    );
  }
}

/// The computer's mark, a title and a line below it, as at the top of the
/// pairing sheet.
class _SheetHeader extends StatelessWidget {
  const _SheetHeader({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: colors.prominent,
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Icon(
            Icons.laptop_mac_outlined,
            size: AppIconSize.regular,
            color: colors.onProminent,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: AppText.sectionTitle.copyWith(
                    fontSize: 22,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              ...children,
            ],
          ),
        ),
      ],
    );
  }
}

class _PairForm extends StatefulWidget {
  const _PairForm({
    required this.host,
    required this.onPair,
    required this.onCancel,
  });
  final HostRepository host;
  final Future<void> Function(String code, String name) onPair;
  final VoidCallback onCancel;

  @override
  State<_PairForm> createState() => _PairFormState();
}

class _PairFormState extends State<_PairForm> {
  final code = TextEditingController(),
      name = TextEditingController(text: 'AgentKib');

  bool get _valid =>
      RegExp(r'^\d{8}$').hasMatch(code.text) && name.text.trim().isNotEmpty;

  @override
  void dispose() {
    code.clear();
    code.dispose();
    name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_valid || widget.host.busy) return;
    await widget.onPair(code.text, name.text.trim());
    if (mounted) setState(code.clear);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final host = widget.host, computer = host.current!;
    final lan = Uri.tryParse(computer.address)?.scheme == 'http';
    final label = AppText.rowSubtitle.copyWith(
      fontWeight: FontWeight.w600,
      color: colors.textSecondary,
    );
    final note = AppText.meta.copyWith(color: colors.textTertiary);
    return AppSheetPage(
      actions: [
        LiquidGlassAction(
          id: 'pair-dismiss',
          label: s.cancel,
          onPressed: widget.onCancel,
        ),
        LiquidGlassAction(
          id: 'pair-submit',
          label: s.pair,
          onPressed: host.busy || !_valid ? null : _submit,
        ),
      ],
      children: [
        _SheetHeader(
          title: s.connectTo(computer.name),
          children: [
            Text(
              computer.address,
              style: appMono.copyWith(
                fontSize: 13,
                color: colors.textSecondary,
              ),
            ),
            if (lan)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.lock_open,
                      size: AppIconSize.tiny,
                      color: colors.waiting.main,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.lanUnencrypted,
                        key: const ValueKey('pair-lan-warning'),
                        style: AppText.meta.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        if (host.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: ErrorNotice(host.error!),
          ),
        const SizedBox(height: 20),
        Text(s.pairCodeLabel, style: label),
        const SizedBox(height: 8),
        PairCodeField(
          controller: code,
          enabled: !host.busy,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline,
              size: AppIconSize.tiny,
              color: colors.textTertiary,
            ),
            const SizedBox(width: 6),
            Expanded(child: Text(s.pairCodeWhere, style: note)),
          ],
        ),
        const SizedBox(height: 20),
        Text(s.deviceName, style: label),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('pair-name'),
          controller: name,
          enabled: !host.busy,
          maxLength: 80,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: s.deviceName,
            helperText: s.deviceNameHint,
            helperMaxLines: 3,
            errorText: name.text.trim().isEmpty ? s.nameRequired : null,
            errorMaxLines: 3,
            counterText: '',
          ),
        ),
      ],
    );
  }
}

/// Eight digits in two groups of four boxes. One text field takes the input,
/// so typing, pasting and one-time-code autofill work as in any field; the
/// boxes only show its value.
class PairCodeField extends StatefulWidget {
  const PairCodeField({
    super.key,
    required this.controller,
    this.enabled = true,
    this.onChanged,
    this.onSubmitted,
  });
  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String>? onChanged, onSubmitted;

  @override
  State<PairCodeField> createState() => _PairCodeFieldState();
}

class _PairCodeFieldState extends State<PairCodeField> {
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(_changed);
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant PairCodeField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final text = widget.controller.text;
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 6.0, dash = 20.0;
        final width = ((constraints.maxWidth - gap * 6 - dash) / 8).clamp(
          20.0,
          52.0,
        );
        Widget box(int index) {
          final active =
              focus.hasFocus &&
              (index == text.length || index == 7 && text.length == 8);
          return Container(
            width: width,
            height: width * 1.3,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: active ? colors.prominent : colors.separator,
                width: active ? 2 : 1,
              ),
            ),
            child: FittedBox(
              child: Text(
                index < text.length ? text[index] : '',
                style: appMono.copyWith(
                  fontSize: 26,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
            ),
          );
        }

        return Stack(
          alignment: Alignment.center,
          children: [
            ExcludeSemantics(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < 8; i++) ...[
                    if (i == 4)
                      SizedBox(
                        width: dash,
                        child: Text(
                          '–',
                          textAlign: TextAlign.center,
                          style: AppText.sectionTitle.copyWith(
                            color: colors.textTertiary,
                          ),
                        ),
                      )
                    else if (i > 0)
                      const SizedBox(width: gap),
                    box(i),
                  ],
                ],
              ),
            ),
            // The field covers the boxes and draws nothing itself.
            Positioned.fill(
              child: TextField(
                key: const ValueKey('pair-code'),
                controller: widget.controller,
                focusNode: focus,
                enabled: widget.enabled,
                autofocus: true,
                showCursor: false,
                enableInteractiveSelection: false,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(8),
                ],
                style: const TextStyle(color: Colors.transparent),
                decoration: InputDecoration.collapsed(
                  hintText: s.codeHint,
                  hintStyle: const TextStyle(color: Colors.transparent),
                ),
                onChanged: widget.onChanged,
                onSubmitted: widget.onSubmitted,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The computer's verification number while it decides. Matching numbers
/// confirm the request is this phone's; otherwise pairing is cancelled.
class _WaitingApproval extends StatelessWidget {
  const _WaitingApproval({required this.host, required this.onCancel});
  final HostRepository host;
  final VoidCallback onCancel;

  /// "472081" as "47 20 81" and eight digits as two groups of four.
  static String grouped(String value) {
    if (RegExp(r'^\d{6}$').hasMatch(value)) {
      return '${value.substring(0, 2)} ${value.substring(2, 4)} ${value.substring(4)}';
    }
    if (RegExp(r'^\d{8}$').hasMatch(value)) {
      return '${value.substring(0, 4)} ${value.substring(4)}';
    }
    return value;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final computer = host.current!;
    final device = host.access?.device?.name;
    final verification = host.access?.pending?.verification ?? '';
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SheetHeader(
              title: s.waitingApproval,
              children: [
                Text(
                  [computer.name, ?device].join(' · '),
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(AppRadius.lg),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 20),
                child: Column(
                  children: [
                    Text(
                      s.verificationDigits,
                      style: AppText.rowSubtitle.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SelectableText(
                        grouped(verification),
                        key: const ValueKey('pair-verification'),
                        style: appMono.copyWith(
                          fontSize: 44,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 2,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      s.verifyOnComputer,
                      textAlign: TextAlign.center,
                      style: AppText.rowTitle.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const LiquidGlassActivityIndicator(size: 20),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    s.waitingApprovalProgress,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.shield_outlined,
                  size: AppIconSize.tiny,
                  color: colors.textTertiary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    s.mismatchHint,
                    style: AppText.meta.copyWith(color: colors.textTertiary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            LiquidGlassButton(
              key: const ValueKey('pair-cancel'),
              id: 'pair-cancel',
              label: s.cancelPairing,
              onPressed: host.busy ? null : onCancel,
            ),
          ],
        ),
      ),
    );
  }
}
