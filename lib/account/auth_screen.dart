import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import 'account_repository.dart';
import 'auth_strings.dart';
import '../ui/chrome.dart';
import '../ui/tokens.dart';
import '../core/strings.dart';

Future<void> openAccountAuthentication(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(builder: (_) => const AccountAuthenticationScreen()),
    );

enum _AuthMode { signIn, signUp, reset }

enum _Factor { authenticator, recovery }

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
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _totp = TextEditingController();
  final _recovery = TextEditingController();
  final _invitation = TextEditingController();
  _AuthMode _mode = _AuthMode.signIn;
  _Factor _factor = _Factor.authenticator;
  NativeAuthConfig? _config;
  bool _loading = true, _submitting = false, _showPassword = false;
  bool _unknown = false, _savedCodes = false;
  bool _closing = false;
  Object? _error;
  String Function(AppLocalizations s)? _notice;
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
        _codes = null;
        _codesGeneration = null;
        _savedCodes = false;
        _clearSecrets();
        _mode = _AuthMode.signIn;
        _form = GlobalKey<FormState>();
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

  void _clearSecrets() {
    for (final c in [_password, _confirmation, _totp, _recovery, _invitation]) {
      c.clear();
    }
    _showPassword = false;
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
      _factor = _Factor.authenticator;
      _unknown = false;
      _error = null;
      _notice = notice;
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
      _notice = null;
    });
    final mode = _mode;
    try {
      switch (mode) {
        case _AuthMode.signIn:
          await _repository.login(
            username: _username.text.trim(),
            password: _password.text,
            totp: _factor == _Factor.authenticator && _totp.text.isNotEmpty
                ? _totp.text
                : null,
            recoveryCode:
                _factor == _Factor.recovery && _recovery.text.trim().isNotEmpty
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
        case _AuthMode.reset:
          await _repository.resetPassword(
            username: _username.text.trim(),
            password: _password.text,
            recoveryCode: _recovery.text.trim(),
          );
          if (!mounted || _closing) return;
          _submitting = false;
          _changeMode(_AuthMode.signIn, notice: (s) => s.resetDone);
      }
    } catch (error) {
      if (!mounted || _closing) return;
      setState(() {
        _error = error;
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
          _error = null;
        }
      });
    } finally {
      if (mounted && !_closing) setState(() => _submitting = false);
    }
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
        appBar: appNavigationBar(context, title: 'AgentKib', back: !codesValid),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: _codes != null
                    ? codesValid
                          ? _recoveryCodes(s)
                          : Text(s.authenticationRequired)
                    : _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _config == null
                    ? Column(
                        children: [
                          _message(
                            s.authErrorText(
                              _error ??
                                  const AccountException(
                                    'native_auth_unavailable',
                                  ),
                            ),
                            error: true,
                          ),
                          const SizedBox(height: 16),
                          LiquidGlassButton(
                            onPressed: _loadConfig,
                            label: s.refresh,
                          ),
                        ],
                      )
                    : _credentials(s),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _message(String message, {bool error = false}) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(
        message,
        style: TextStyle(
          color: error ? Theme.of(context).colorScheme.error : null,
        ),
      ),
    ),
  );

  Widget _credentials(AppLocalizations s) => AutofillGroup(
    key: ValueKey(_mode),
    onDisposeAction: AutofillContextAction.cancel,
    child: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_title(s), style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 16),
          if (_mode == _AuthMode.signIn) _message(s.loginHint),
          if (_mode == _AuthMode.reset) _message(s.resetHint),
          if (_error != null) _message(s.authErrorText(_error!), error: true),
          if (_notice != null) _message(_notice!(s)),
          _field(
            'username',
            _username,
            s.username,
            autofillHints: const [AutofillHints.username],
            maxLength: 32,
            validator: (value) =>
                RegExp(r'^[A-Za-z0-9_-]{3,32}$').hasMatch(value?.trim() ?? '')
                ? null
                : s.usernameHint,
          ),
          _field(
            'password',
            _password,
            _mode == _AuthMode.reset ? s.newPassword : s.password,
            secret: true,
            autofillHints: [
              _mode == _AuthMode.signIn
                  ? AutofillHints.password
                  : AutofillHints.newPassword,
            ],
            helper: _mode == _AuthMode.signIn ? null : s.passwordHint,
            maxLength: 256,
            validator: (value) => value == null || value.isEmpty
                ? s.fieldRequired
                : _mode != _AuthMode.signIn && value.length < 12
                ? s.passwordHint
                : null,
          ),
          if (_mode != _AuthMode.signIn)
            _field(
              'confirm-password',
              _confirmation,
              s.confirmPassword,
              secret: true,
              maxLength: 256,
              autofillHints: const [AutofillHints.newPassword],
              validator: (value) =>
                  value == _password.text ? null : s.passwordMismatch,
            ),
          if (_mode == _AuthMode.signIn) ...[
            const SizedBox(height: 4),
            Text(s.verification, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            LiquidGlassSegmentedControl<_Factor>(
              key: const ValueKey('auth-factor'),
              segments: [
                for (final factor in _Factor.values)
                  LiquidGlassSegment(
                    value: factor,
                    label: switch (factor) {
                      _Factor.authenticator => s.authenticator,
                      _Factor.recovery => s.recovery,
                    },
                  ),
              ],
              selected: _factor,
              onChanged: (value) {
                if (_submitting) return;
                setState(() {
                  _factor = value;
                  _totp.clear();
                  _recovery.clear();
                });
              },
            ),
            const SizedBox(height: 12),
            if (_factor == _Factor.authenticator)
              _field(
                'totp',
                _totp,
                s.authenticator,
                keyboard: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                maxLength: 6,
                validator: (value) =>
                    value == null ||
                        value.isEmpty ||
                        RegExp(r'^\d{6}$').hasMatch(value)
                    ? null
                    : s.totpError,
              )
            else
              _field(
                'recovery',
                _recovery,
                s.recovery,
                maxLength: 128,
                secret: true,
              ),
            _message(s.verificationHint),
          ],
          if (_mode == _AuthMode.reset)
            _field(
              'recovery',
              _recovery,
              s.recovery,
              maxLength: 128,
              secret: true,
              validator: (value) =>
                  value?.trim().isNotEmpty == true ? null : s.fieldRequired,
            ),
          if (_mode == _AuthMode.signUp && _config!.signupRequiresCode)
            _field(
              'signup-code',
              _invitation,
              s.invitation,
              maxLength: 256,
              validator: (value) =>
                  value?.trim().isNotEmpty == true ? null : s.fieldRequired,
            ),
          const SizedBox(height: 12),
          LiquidGlassButton(
            key: const ValueKey('auth-submit'),
            prominent: true,
            loading: _submitting,
            onPressed: _submitting || _unknown ? null : _submit,
            label: _title(s),
          ),
          const SizedBox(height: 12),
          if (_mode == _AuthMode.signIn) ...[
            TextButton(
              key: const ValueKey('auth-mode-reset'),
              onPressed: _submitting
                  ? null
                  : () => _changeMode(_AuthMode.reset),
              child: Text(s.forgot),
            ),
            if (_config!.signupEnabled)
              TextButton(
                key: const ValueKey('auth-mode-signup'),
                onPressed: _submitting
                    ? null
                    : () => _changeMode(_AuthMode.signUp),
                child: Text(s.signUp),
              )
            else
              _message(s.signupDisabled),
          ] else
            TextButton(
              key: const ValueKey('auth-mode-login'),
              onPressed: _submitting
                  ? null
                  : () => _changeMode(_AuthMode.signIn),
              child: Text(s.backToLogin),
            ),
        ],
      ),
    ),
  );

  Widget _field(
    String key,
    TextEditingController controller,
    String label, {
    String? helper,
    bool secret = false,
    int? maxLength,
    TextInputType? keyboard,
    List<String>? autofillHints,
    String? Function(String?)? validator,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      key: ValueKey('auth-$key'),
      controller: controller,
      enabled: !_submitting && !_unknown,
      obscureText: secret && !_showPassword,
      autocorrect: false,
      enableSuggestions: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      keyboardType:
          keyboard ??
          (secret ? TextInputType.visiblePassword : TextInputType.text),
      textInputAction: TextInputAction.next,
      autofillHints: autofillHints,
      maxLength: maxLength,
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 3,
        errorMaxLines: 3,
        counterText: '',
        suffixIcon: secret
            ? IconButton(
                tooltip: _showPassword
                    ? context.strings.hidePassword
                    : context.strings.showPassword,
                onPressed: _submitting || _unknown
                    ? null
                    : () => setState(() => _showPassword = !_showPassword),
                icon: Icon(
                  _showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              )
            : null,
      ),
    ),
  );

  Widget _recoveryCodes(AppLocalizations s) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(s.recoveryCodes, style: Theme.of(context).textTheme.headlineMedium),
      const SizedBox(height: 16),
      _message(s.registrationCodesHint),
      SelectableText(
        _codes!.join('\n'),
        key: const ValueKey('auth-recovery-codes'),
        style: Theme.of(
          context,
        ).textTheme.titleMedium?.merge(appMono).copyWith(height: 1.8),
      ),
      const SizedBox(height: 16),
      OutlinedButton.icon(
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: _codes!.join('\n')));
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(s.copied)));
          }
        },
        icon: const Icon(Icons.copy),
        label: Text(s.copy),
      ),
      CheckboxListTile(
        key: const ValueKey('auth-recovery-confirm'),
        value: _savedCodes,
        contentPadding: EdgeInsets.zero,
        title: Text(s.savedCodes),
        onChanged: (value) => setState(() => _savedCodes = value == true),
      ),
      const SizedBox(height: 12),
      LiquidGlassButton(
        key: const ValueKey('auth-finish'),
        prominent: true,
        onPressed: !_savedCodes
            ? null
            : () {
                setState(() => _codes = null);
                // Rebuild PopScope before popping; codes may not be skipped by back.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) Navigator.pop(context);
                });
              },
        label: s.continueAction,
      ),
    ],
  );
}
