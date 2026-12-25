import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';

class AppLockScreen extends ConsumerStatefulWidget {
  const AppLockScreen({super.key, this.onUnlocked});

  final VoidCallback? onUnlocked;

  @override
  ConsumerState<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends ConsumerState<AppLockScreen> {
  static const int _maxPinLength = 6;
  static const int _minPinLength = 4;

  String _pin = '';
  String? _error;
  bool _verifying = false;
  bool _biometricReady = false;

  @override
  void initState() {
    super.initState();
    _initBiometric();
  }

  Future<void> _initBiometric() async {
    final service = ref.read(appLockServiceProvider);
    final enabled = await service.isBiometricEnabled();
    final available = enabled ? await service.isBiometricAvailable() : false;
    if (!mounted) return;
    setState(() {
      _biometricReady = enabled && available;
    });
    if (_biometricReady) {
      await _tryBiometric();
    }
  }

  Future<void> _tryBiometric() async {
    if (_verifying || !mounted) return;
    final l10n = AppLocalizations.of(context);
    final service = ref.read(appLockServiceProvider);
    final ok = await service.authenticateWithBiometric(
      l10n.tr('unlockWithBiometric'),
    );
    if (!mounted) return;
    if (ok) {
      _completeUnlock();
    }
  }

  void _completeUnlock() {
    ref.read(appUnlockedProvider.notifier).state = true;
    if (widget.onUnlocked != null) {
      widget.onUnlocked!();
      return;
    }
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  void _onDigit(String digit) {
    if (_verifying || _pin.length >= _maxPinLength) return;
    setState(() {
      _error = null;
      _pin += digit;
    });
  }

  void _onBackspace() {
    if (_verifying || _pin.isEmpty) return;
    setState(() {
      _error = null;
      _pin = _pin.substring(0, _pin.length - 1);
    });
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    if (_pin.length < _minPinLength) {
      setState(() => _error = l10n.tr('pinMinLength'));
      return;
    }

    setState(() {
      _verifying = true;
      _error = null;
    });

    final ok = await ref.read(appLockServiceProvider).verifyPin(_pin);
    if (!mounted) return;
    if (ok) {
      _completeUnlock();
      return;
    }

    setState(() {
      _verifying = false;
      _pin = '';
      _error = l10n.tr('wrongPin');
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final dotCount = _pin.length > _minPinLength ? _pin.length : _minPinLength;
    final visibleDots = dotCount.clamp(_minPinLength, _maxPinLength);

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            children: [
              const Spacer(),
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.lock_rounded,
                  size: 34,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                l10n.tr('appLocked'),
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.tr('enterPin'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 28),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(visibleDots, (index) {
                    final filled = index < _pin.length;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                      width: filled ? 18 : 15,
                      height: filled ? 18 : 15,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: filled
                            ? theme.colorScheme.primary
                            : Colors.transparent,
                        border: Border.all(
                          color: _error != null
                              ? WhatMashColors.expenseFor(theme.brightness)
                              : (filled
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.outline),
                          width: 2,
                        ),
                      ),
                    );
                  }),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 22,
                child: _verifying
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : (_error != null
                          ? Text(
                              _error!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: WhatMashColors.expenseFor(
                                  theme.brightness,
                                ),
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          : null),
              ),
              const Spacer(),
              Directionality(
                textDirection: TextDirection.ltr,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: Column(
                    children: [
                      _buildRow(['1', '2', '3']),
                      const SizedBox(height: 12),
                      _buildRow(['4', '5', '6']),
                      const SizedBox(height: 12),
                      _buildRow(['7', '8', '9']),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _biometricReady
                                ? _KeypadActionButton(
                                    icon: Icons.fingerprint_rounded,
                                    tooltip: l10n.tr('unlockWithBiometric'),
                                    onTap: _tryBiometric,
                                  )
                                : const SizedBox(height: 64),
                          ),
                          const SizedBox(width: 12),
                          Expanded(child: _KeypadDigitButton('0', _onDigit)),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _KeypadActionButton(
                              icon: Icons.backspace_outlined,
                              tooltip: l10n.tr('delete'),
                              onTap: _onBackspace,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: FilledButton.icon(
                  onPressed: _verifying || _pin.length < _minPinLength
                      ? null
                      : _submit,
                  icon: const Icon(Icons.lock_open_rounded),
                  label: Text(l10n.tr('confirm')),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(List<String> digits) {
    return Row(
      children: [
        Expanded(child: _KeypadDigitButton(digits[0], _onDigit)),
        const SizedBox(width: 12),
        Expanded(child: _KeypadDigitButton(digits[1], _onDigit)),
        const SizedBox(width: 12),
        Expanded(child: _KeypadDigitButton(digits[2], _onDigit)),
      ],
    );
  }
}

class _KeypadDigitButton extends StatelessWidget {
  const _KeypadDigitButton(this.digit, this.onPressed);

  final String digit;
  final ValueChanged<String> onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.cardTheme.color ?? theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: () => onPressed(digit),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          height: 64,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Text(
            digit,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _KeypadActionButton extends StatelessWidget {
  const _KeypadActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            height: 64,
            child: Center(
              child: Icon(icon, color: theme.colorScheme.onSurface, size: 26),
            ),
          ),
        ),
      ),
    );
  }
}
