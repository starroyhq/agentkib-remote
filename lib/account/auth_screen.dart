import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import 'account_repository.dart';
import 'account_scope.dart';
import 'auth_strings.dart';
import 'factor_fields.dart';
import 'recovery_codes_sheet.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/tokens.dart';
import '../core/strings.dart';

/// Opens sign-in. Completes with true when the person chose to connect a
/// computer by scanning instead; the page that opened sign-in owns the
/// connection flow and starts the scan. A computer paired that way stays
/// separate from the account.
Future<bool> openAccountAuthentication(BuildContext context) async =>
    await Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute(builder: (_) => const AccountAuthenticationScreen()),
    ) ==
    true;

enum _AuthMode { signIn, signUp, reset }

class AccountAuthenticationScreen extends ConsumerStatefulWidget {
  const AccountAuthenticationScreen({super.key});
  @override
  ConsumerState<AccountAuthenticationScreen> createState() =>
      _AccountAuthenticationScreenState();
}

class _AccountAuthenticationScreenState
    extends ConsumerState<AccountAuthenticationScreen> {
  late final AccountRepository _repository;
  var _form = GlobalKey<FormState>();
  final _messageKey = GlobalKey();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _totp = TextEditingController();
  final _recovery = TextEditingController();
  final _invitation = TextEditingController();
  _AuthMode _mode = _AuthMode.signIn;
  SecondFactor _factor = SecondFactor.authenticator;
  NativeAuthConfig? _config;
  bool _loading = true, _submitting = false;
  bool _unknown = false;
  bool _closing = false;
  Object? _error;

  /// Server errors that belong to one field, by the field's key.
  Map<String, Object> _fieldErrors = const {};
  String Function(AppLocalizations s)? _notice;

  /// Whether [_notice] reports an outcome that could not be confirmed.
  bool _noticeUncertain = false;
  List<String>? _codes;
  int? _codesGeneration;

  @override
  void initState() {
    super.initState();
    _repository = ref.read(accountProvider);
    _repository.addListener(_accountChanged);
    unawaited(_loadConfig());
  }

  void _accountChanged() {
    if (!mounted || _closing) return;
    setState(() {
      if (_codes != null &&
          (_codesGeneration != _repository.identityGeneration ||
              _repository.profile == null)) {
        // The recovery-code sheet closes itself; the form starts over.
        _codes = null;
        _codesGeneration = null;
        _clearSecrets();
        _mode = _AuthMode.signIn;
        _form = GlobalKey<FormState>();
        _fieldErrors = const {};
        _error = const AccountException('authentication_required');
      }
    });
  }

  Future<void> _loadConfig() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final value = await _repository.nativeAuthConfig();
      if (mounted && !_closing) setState(() => _config = value);
    } catch (error) {
      if (mounted && !_closing) setState(() => _error = error);
    } finally {
      if (mounted && !_closing) setState(() => _loading = false);
    }
  }

  /// Empties every secret field; secret fields hide their text again once
  /// empty.
  void _clearSecrets() {
    for (final c in [_password, _confirmation, _totp, _recovery, _invitation]) {
      c.clear();
    }
  }

  @override
  void dispose() {
    _repository.removeListener(_accountChanged);
    // Cancel immediately, before the route's in-flight result can establish a
    // new identity. Completed sign-ins and the recovery-code screen are no-ops.
    unawaited(_repository.cancelAuthentication());
    for (final c in [
      _username,
      _password,
      _confirmation,
      _totp,
      _recovery,
      _invitation,
    ]) {
      c.clear();
      c.dispose();
    }
    _codes = null;
    super.dispose();
  }

  String _title(AppLocalizations s) => switch (_mode) {
    _AuthMode.signIn => s.signIn,
    _AuthMode.signUp => s.signUp,
    _AuthMode.reset => s.reset,
  };

  void _changeMode(
    _AuthMode mode, {
    String Function(AppLocalizations s)? notice,
  }) {
    if (_submitting) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _clearSecrets();
      _form = GlobalKey<FormState>();
      _mode = mode;
      _factor = SecondFactor.authenticator;
      _unknown = false;
      _error = null;
      _fieldErrors = const {};
      _notice = notice;
      _noticeUncertain = false;
    });
  }

  /// The field a rejected request points at, so its message shows there.
  static String? _errorField(Object error, _AuthMode mode) {
    if (error is! AccountException || error.uncertain || error.status == 429) {
      return null;
    }
    return switch (error.code) {
      'invalid_username' ||
      'username_unavailable' when mode == _AuthMode.signUp => 'username',
      'password_policy' when mode != _AuthMode.signIn => 'password',
      'invalid_signup_code' when mode == _AuthMode.signUp => 'signup-code',
      'invalid_recovery_code' => 'recovery',
      _ => null,
    };
  }

  void _fieldChanged(String key) {
    if (!_fieldErrors.containsKey(key)) return;
    setState(() => _fieldErrors = {..._fieldErrors}..remove(key));
  }

  /// Brings a new message below the submit button into view.
  void _revealMessage() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _messageKey.currentContext;
      if (target != null && target.mounted) {
        unawaited(
          Scrollable.ensureVisible(
            target,
            duration: const Duration(milliseconds: 200),
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ),
        );
      }
    });
  }

  Future<void> _submit() async {
    if (_submitting ||
        _unknown ||
        _config == null ||
        !_form.currentState!.validate()) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _error = null;
      _fieldErrors = const {};
      _notice = null;
      _noticeUncertain = false;
    });
    final mode = _mode;
    var showCodes = false;
    try {
      switch (mode) {
        case _AuthMode.signIn:
          await _repository.login(
            username: _username.text.trim(),
            password: _password.text,
            totp: _factor == SecondFactor.authenticator && _totp.text.isNotEmpty
                ? _totp.text
                : null,
            recoveryCode:
                _factor == SecondFactor.recovery &&
                    _recovery.text.trim().isNotEmpty
                ? _recovery.text.trim()
                : null,
          );
          if (!mounted || _closing) return;
          TextInput.finishAutofillContext();
          _clearSecrets();
          Navigator.pop(context);
        case _AuthMode.signUp:
          final codes = await _repository.signup(
            username: _username.text.trim(),
            password: _password.text,
            signupCode: _config!.signupRequiresCode
                ? _invitation.text.trim()
                : null,
          );
          if (!mounted || _closing) return;
          TextInput.finishAutofillContext();
          setState(() {
            _clearSecrets();
            _codes = codes;
            _codesGeneration = _repository.identityGeneration;
          });
          showCodes = true;
        case _AuthMode.reset:
          await _repository.resetPassword(
            username: _username.text.trim(),
            password: _password.text,
            recoveryCode: _recovery.text.trim(),
          );
          if (!mounted || _closing) return;
          _submitting = false;
          _changeMode(_AuthMode.signIn, notice: (s) => s.resetDone);
          _revealMessage();
      }
    } catch (error) {
      if (!mounted || _closing) return;
      setState(() {
        final field = _errorField(error, mode);
        if (field != null) {
          _fieldErrors = {field: error};
        } else {
          _error = error;
        }
        if (error is AccountException && error.uncertain) {
          // Explicitly abandon one-time factors; never offer a retry that can
          // silently replay a consumed recovery code or duplicate registration.
          _clearSecrets();
          _unknown = mode != _AuthMode.signIn;
          _notice = switch (mode) {
            _AuthMode.signUp => (s) => s.signupUnknown,
            _AuthMode.reset => (s) => s.resetUnknown,
            _AuthMode.signIn => (s) => s.loginUnknown,
          };
          _noticeUncertain = true;
          _error = null;
        }
      });
      _revealMessage();
    } finally {
      if (mounted && !_closing) setState(() => _submitting = false);
    }
    if (showCodes && mounted && !_closing) await _presentCodes();
  }

  /// Shows the new account's recovery codes. The page stays until the user
  /// confirms they saved them, then returns to where sign-in started.
  Future<void> _presentCodes() async {
    final codes = _codes;
    if (codes == null) return;
    final confirmed = await showRecoveryCodesSheet(
      context,
      codes: codes,
      message: context.strings.registrationCodesHint,
      identity: AccountIdentity(_repository),
      keyPrefix: 'auth-recovery',
      continueId: 'auth-finish',
    );
    if (!confirmed || !mounted || _closing) return;
    setState(() => _codes = null);
    // Rebuild PopScope before popping; codes may not be skipped by back.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final account = _repository;
    final codesValid =
        _codes != null &&
        _codesGeneration == account.identityGeneration &&
        account.profile != null;
    return PopScope(
      canPop: !codesValid,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _closing = true;
          unawaited(_repository.cancelAuthentication());
        }
      },
      child: Scaffold(
        // The page names itself with a large title below the bar.
        appBar: appNavigationBar(context, title: '', back: !codesValid),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.gutter,
                    4,
                    AppSpace.gutter,
                    32,
                  ),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: ConstrainedBox(
                    // A form shorter than the page leaves the way to connect
                    // without an account at its foot.
                    constraints: BoxConstraints(
                      minHeight: (constraints.maxHeight - 36).clamp(
                        0.0,
                        double.infinity,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _loading
                            ? const Padding(
                                padding: EdgeInsets.only(top: 80),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            : _config == null
                            ? _unavailable(s)
                            : _credentials(s),
                        if (!_loading && _mode == _AuthMode.signIn)
                          Padding(
                            padding: const EdgeInsets.only(top: 24),
                            child: Center(child: _scanEntry(s)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _heading(String title, String? description) {
    final colors = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: AppText.largeTitle.copyWith(color: colors.textPrimary),
          ),
        ),
        if (description != null) ...[
          const SizedBox(height: 8),
          Text(
            description,
            style: AppText.rowTitle.copyWith(
              fontSize: 16,
              fontWeight: FontWeight.w400,
              height: 1.45,
              color: colors.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _unavailable(AppLocalizations s) {
    final error = _error ?? const AccountException('native_auth_unavailable');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(s.signIn, null),
        ErrorNotice(error, message: s.authErrorText(error)),
        const SizedBox(height: 16),
        LiquidGlassButton(onPressed: _loadConfig, label: s.refresh),
      ],
    );
  }

  Widget _credentials(AppLocalizations s) {
    final colors = AppColors.of(context);
    final enabled = !_submitting && !_unknown;
    final signIn = _mode == _AuthMode.signIn;
    String? fieldError(String key) =>
        _fieldErrors[key] == null ? null : s.authErrorText(_fieldErrors[key]!);
    final username = AppTextField(
      fieldKey: const ValueKey('auth-username'),
      controller: _username,
      label: s.username,
      enabled: enabled,
      autofillHints: const [AutofillHints.username],
      maxLength: 32,
      helper: _mode == _AuthMode.signUp ? s.usernameHint : null,
      errorText: fieldError('username'),
      onChanged: (_) => _fieldChanged('username'),
      validator: (value) =>
          RegExp(r'^[A-Za-z0-9_-]{3,32}$').hasMatch(value?.trim() ?? '')
          ? null
          : s.usernameHint,
    );
    final password = AppTextField(
      fieldKey: const ValueKey('auth-password'),
      controller: _password,
      label: _mode == _AuthMode.reset ? s.newPassword : s.password,
      enabled: enabled,
      secret: true,
      autofillHints: [
        signIn ? AutofillHints.password : AutofillHints.newPassword,
      ],
      helper: signIn ? null : s.passwordHint,
      errorText: fieldError('password'),
      onChanged: (_) => _fieldChanged('password'),
      maxLength: 256,
      validator: (value) => value == null || value.isEmpty
          ? s.fieldRequired
          : !signIn && value.length < 12
          ? s.passwordHint
          : null,
    );
    final confirmation = AppTextField(
      fieldKey: const ValueKey('auth-confirm-password'),
      controller: _confirmation,
      label: s.confirmPassword,
      enabled: enabled,
      secret: true,
      maxLength: 256,
      autofillHints: const [AutofillHints.newPassword],
      validator: (value) => value == _password.text ? null : s.passwordMismatch,
    );
    return AutofillGroup(
      key: ValueKey(_mode),
      onDisposeAction: AutofillContextAction.cancel,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _heading(_title(s), switch (_mode) {
              _AuthMode.signIn => s.loginHint,
              _AuthMode.reset => s.resetHint,
              _AuthMode.signUp => null,
            }),
            username,
            if (_mode == _AuthMode.reset)
              AppTextField(
                fieldKey: const ValueKey('auth-recovery'),
                controller: _recovery,
                label: s.recovery,
                enabled: enabled,
                secret: true,
                mono: true,
                maxLength: 128,
                errorText: fieldError('recovery'),
                onChanged: (_) => _fieldChanged('recovery'),
                validator: (value) =>
                    value?.trim().isNotEmpty == true ? null : s.fieldRequired,
              ),
            password,
            if (!signIn) confirmation,
            if (signIn)
              SecondFactorFields(
                factor: _factor,
                enabled: enabled,
                totp: _totp,
                recovery: _recovery,
                recoveryError: fieldError('recovery'),
                onRecoveryChanged: (_) => _fieldChanged('recovery'),
                onFactorChanged: (value) => setState(() {
                  _factor = value;
                  _totp.clear();
                  _recovery.clear();
                  _fieldErrors = {..._fieldErrors}..remove('recovery');
                }),
              ),
            if (_mode == _AuthMode.signUp && _config!.signupRequiresCode)
              AppTextField(
                fieldKey: const ValueKey('auth-signup-code'),
                controller: _invitation,
                label: s.invitation,
                enabled: enabled,
                maxLength: 256,
                textInputAction: TextInputAction.done,
                errorText: fieldError('signup-code'),
                onChanged: (_) => _fieldChanged('signup-code'),
                validator: (value) =>
                    value?.trim().isNotEmpty == true ? null : s.fieldRequired,
              ),
            const SizedBox(height: 6),
            LiquidGlassButton(
              key: const ValueKey('auth-submit'),
              prominent: true,
              loading: _submitting,
              onPressed: _submitting || _unknown ? null : _submit,
              label: _title(s),
            ),
            // Revealing a result also brings the way on, such as "Back to
            // sign in" below an unknown outcome, into view.
            KeyedSubtree(
              key: _messageKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_notice != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: OutcomeBanner(
                        message: _notice!(s),
                        icon: _noticeUncertain
                            ? Icons.help_outline
                            : Icons.check_circle_outline,
                        tone: _noticeUncertain
                            ? StatusTone.verify
                            : StatusTone.completed,
                      ),
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: ErrorNotice(
                        _error!,
                        message: s.authErrorText(_error!),
                      ),
                    ),
                  const SizedBox(height: 12),
                  _links(s, colors),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Pairing a computer by its QR code needs no account: closes sign-in so
  /// the page that opened it starts the scan.
  Widget _scanEntry(AppLocalizations s) {
    final colors = AppColors.of(context);
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ExcludeSemantics(
          child: Icon(
            Icons.qr_code_scanner,
            size: AppIconSize.small,
            color: colors.textTertiary,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          s.noSignInNeeded,
          style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
        ),
        TextButton(
          key: const ValueKey('auth-scan'),
          style: TextButton.styleFrom(
            foregroundColor: colors.textPrimary,
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
          onPressed: _submitting ? null : () => Navigator.pop(context, true),
          child: Text(
            s.scanConnect,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }

  /// Switching between signing in, creating an account and resetting the
  /// password.
  Widget _links(AppLocalizations s, AppColors colors) {
    TextButton link(String key, String label, _AuthMode mode) => TextButton(
      key: ValueKey('auth-mode-$key'),
      style: TextButton.styleFrom(foregroundColor: colors.textPrimary),
      onPressed: _submitting ? null : () => _changeMode(mode),
      child: Text(label),
    );
    if (_mode != _AuthMode.signIn) {
      return Center(child: link('login', s.backToLogin, _AuthMode.signIn));
    }
    return Column(
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            link('reset', s.forgot, _AuthMode.reset),
            if (_config!.signupEnabled) ...[
              ExcludeSemantics(
                child: SizedBox(
                  height: 16,
                  child: VerticalDivider(width: 9, color: colors.separator),
                ),
              ),
              link('signup', s.signUp, _AuthMode.signUp),
            ],
          ],
        ),
        if (!_config!.signupEnabled)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              s.signupDisabled,
              textAlign: TextAlign.center,
              style: AppText.meta.copyWith(
                height: 1.4,
                color: colors.textTertiary,
              ),
            ),
          ),
      ],
    );
  }
}
