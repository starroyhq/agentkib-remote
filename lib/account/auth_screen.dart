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
import '../ui/status_tag.dart' show reduceMotionOf;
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
    extends ConsumerState<AccountAuthenticationScreen>
    with WidgetsBindingObserver {
  late final AccountRepository _repository;
  var _form = GlobalKey<FormState>();
  final _messageKey = GlobalKey();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _totp = TextEditingController();
  final _recovery = TextEditingController();
  _AuthMode _mode = _AuthMode.signIn;
  bool _verifying = false;
  Timer? _verificationTimer;
  int? _verificationGeneration;
  int _attempt = 0;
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
    WidgetsBinding.instance.addObserver(this);
    _repository = ref.read(accountProvider);
    _repository.addListener(_accountChanged);
    unawaited(_loadConfig());
  }

  void _accountChanged() {
    if (!mounted || _closing) return;
    setState(() {
      if (_verifying &&
          !_submitting &&
          _verificationGeneration != _repository.identityGeneration) {
        _clearVerification();
        _clearSecrets();
        _form = GlobalKey<FormState>();
        _error = const AccountException('authentication_required');
      }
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
    for (final c in [_password, _confirmation, _totp, _recovery]) {
      c.clear();
    }
  }

  void _clearVerification() {
    _verificationTimer?.cancel();
    _verificationTimer = null;
    _verificationGeneration = null;
    _verifying = false;
    _totp.clear();
  }

  void _startVerification() {
    final deadline = _repository.loginVerificationExpiresAt!;
    _verificationTimer?.cancel();
    setState(() {
      _verifying = true;
      _verificationGeneration = _repository.identityGeneration;
      _form = GlobalKey<FormState>();
      _clearSecrets();
    });
    _verificationTimer = Timer(
      deadline.difference(DateTime.now()),
      _expireVerification,
    );
  }

  void _expireVerification() {
    if (!mounted || _closing || !_verifying) return;
    ++_attempt;
    unawaited(_repository.cancelAuthentication());
    setState(() {
      _clearVerification();
      _clearSecrets();
      _submitting = false;
      _form = GlobalKey<FormState>();
      _fieldErrors = const {};
      _error = const AccountException('login_challenge_expired');
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _verifying &&
        !(_repository.loginVerificationExpiresAt?.isAfter(DateTime.now()) ??
            false)) {
      _expireVerification();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _verificationTimer?.cancel();
    _repository.removeListener(_accountChanged);
    // Cancel immediately, before the route's in-flight result can establish a
    // new identity. Completed sign-ins and the recovery-code screen are no-ops.
    unawaited(_repository.cancelAuthentication());
    for (final c in [_username, _password, _confirmation, _totp, _recovery]) {
      c.clear();
      c.dispose();
    }
    _codes = null;
    super.dispose();
  }

  String _title(AppLocalizations s) => _verifying
      ? s.verification
      : switch (_mode) {
          _AuthMode.signIn => s.signIn,
          _AuthMode.signUp => s.signUp,
          _AuthMode.reset => s.reset,
        };

  void _changeMode(
    _AuthMode mode, {
    String Function(AppLocalizations s)? notice,
    bool cancelPending = false,
  }) {
    if (_submitting && !cancelPending) return;
    ++_attempt;
    unawaited(_repository.cancelAuthentication());
    FocusScope.of(context).unfocus();
    setState(() {
      _clearSecrets();
      _clearVerification();
      _submitting = false;
      _form = GlobalKey<FormState>();
      _mode = mode;
      _unknown = false;
      _error = null;
      _fieldErrors = const {};
      _notice = notice;
      _noticeUncertain = false;
    });
  }

  /// The field a rejected request points at, so its message shows there.
  static String? _errorField(
    Object error,
    _AuthMode mode, {
    bool verifying = false,
  }) {
    if (error is! AccountException || error.uncertain || error.status == 429) {
      return null;
    }
    return switch (error.code) {
      'invalid_username' ||
      'username_unavailable' when mode == _AuthMode.signUp => 'username',
      'password_policy' when mode != _AuthMode.signIn => 'password',
      'invalid_recovery_code' when mode == _AuthMode.reset => 'recovery',
      'invalid_totp' when verifying => 'totp',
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
            duration: reduceMotionOf(target)
                ? Duration.zero
                : const Duration(milliseconds: 200),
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
    final attempt = ++_attempt;
    var showCodes = false;
    try {
      switch (mode) {
        case _AuthMode.signIn:
          if (_verifying) {
            final work = _repository.verifyLogin(totp: _totp.text);
            _totp.clear();
            await work;
          } else {
            final work = _repository.login(
              username: _username.text.trim(),
              password: _password.text,
            );
            _password.clear();
            await work;
          }
          if (!mounted || _closing || attempt != _attempt) return;
          if (_repository.needsLoginVerification) {
            _startVerification();
            return;
          }
          TextInput.finishAutofillContext();
          _clearSecrets();
          _clearVerification();
          Navigator.pop(context);
        case _AuthMode.signUp:
          final codes = await _repository.signup(
            username: _username.text.trim(),
            password: _password.text,
          );
          if (!mounted || _closing || attempt != _attempt) return;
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
          if (!mounted || _closing || attempt != _attempt) return;
          _submitting = false;
          _changeMode(_AuthMode.signIn, notice: (s) => s.resetDone);
          _revealMessage();
      }
    } catch (error) {
      if (!mounted || _closing || attempt != _attempt) return;
      setState(() {
        if (_verifying && !_repository.needsLoginVerification) {
          _clearVerification();
          _form = GlobalKey<FormState>();
        }
        final field = _errorField(error, mode, verifying: _verifying);
        if (field != null) {
          _fieldErrors = {field: error};
        } else {
          _error = error;
        }
        if (error is AccountException && error.uncertain) {
          // Explicitly abandon one-time factors and return only a safe-path
          // action; never offer resubmitting signup, reset, or verification.
          _clearSecrets();
          _clearVerification();
          unawaited(_repository.cancelAuthentication());
          _unknown = true;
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
      if (mounted && !_closing && attempt == _attempt) {
        setState(() => _submitting = false);
      }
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
      canPop: !codesValid && !_verifying,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _closing = true;
          unawaited(_repository.cancelAuthentication());
        } else if (_verifying) {
          _changeMode(_AuthMode.signIn, cancelPending: true);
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
                            ? const DelayedSpinner(
                                padding: EdgeInsets.only(top: 80),
                              )
                            : _config == null
                            ? _unavailable(s)
                            : _unknown
                            ? _unknownOutcome(s)
                            : _credentials(s),
                        if (!_loading && !_unknown && _mode == _AuthMode.signIn)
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
        LiquidGlassButton(onPressed: _loadConfig, label: s.retry),
      ],
    );
  }

  /// Safe-path screen shown when signup, password reset, or sign-in returns an
  /// unconfirmed outcome: short status word + one safe-path button only, with
  /// no form or button to resubmit registration, recovery codes, or TOTP.
  Widget _unknownOutcome(AppLocalizations s) {
    final isSignIn = _mode == _AuthMode.signIn;
    return Column(
      key: _messageKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(_title(s), null),
        if (_notice != null)
          OutcomeBanner(
            message: _notice!(s),
            icon: Icons.help_outline,
            tone: StatusTone.verify,
          ),
        const SizedBox(height: 20),
        LiquidGlassButton(
          key: ValueKey(isSignIn ? 'auth-sign-in-again' : 'auth-mode-login'),
          prominent: true,
          onPressed: _submitting ? null : () => _changeMode(_AuthMode.signIn),
          label: isSignIn ? s.signInAgain : s.goToSignIn,
        ),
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
            _heading(
              _title(s),
              _verifying
                  ? s.loginVerificationHint
                  : switch (_mode) {
                      _AuthMode.signIn => null,
                      _AuthMode.reset => s.resetHint,
                      _AuthMode.signUp => null,
                    },
            ),
            if (_verifying)
              AuthenticatorCodeField(
                controller: _totp,
                enabled: enabled,
                autofocus: true,
                errorText: fieldError('totp'),
                onChanged: (_) => _fieldChanged('totp'),
              ),
            if (!_verifying) ...[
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
            ],
            const SizedBox(height: 6),
            LiquidGlassButton(
              key: const ValueKey('auth-submit'),
              prominent: true,
              loading: _submitting,
              onPressed: _submitting || _unknown ? null : _submit,
              label: _verifying ? s.confirm : _title(s),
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
    if (_mode != _AuthMode.signIn || _verifying) {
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
                color: colors.textSecondary,
              ),
            ),
          ),
      ],
    );
  }
}
