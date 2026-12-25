import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/errors/app_exception.dart';

class AppLockService {
  AppLockService({this._prefs, LocalAuthentication? localAuth})
    : _localAuth = localAuth ?? LocalAuthentication();

  final SharedPreferences? _prefs;
  final LocalAuthentication _localAuth;

  static const String _keyPinEnabled = 'whatmash_lock_pin_enabled';
  static const String _keyPinSalt = 'whatmash_lock_pin_salt_b64';
  static const String _keyPinHash = 'whatmash_lock_pin_hash_b64';
  static const String _keyPinIterations = 'whatmash_lock_pin_iterations';
  static const String _keyBiometricEnabled = 'whatmash_lock_biometric_enabled';

  static const int _defaultIterations = 50000;
  static final RegExp _pinFormatRegex = RegExp(r'^[0-9]{4,6}$');

  Future<SharedPreferences> _getPrefs() async {
    return _prefs ?? await SharedPreferences.getInstance();
  }

  Future<bool> isPinEnabled() async {
    final prefs = await _getPrefs();
    final enabled = prefs.getBool(_keyPinEnabled) ?? false;
    final hasHash =
        prefs.getString(_keyPinHash) != null &&
        prefs.getString(_keyPinSalt) != null;
    return enabled && hasHash;
  }

  Future<bool> isBiometricEnabled() async {
    final prefs = await _getPrefs();
    return prefs.getBool(_keyBiometricEnabled) ?? false;
  }

  /// Stores only a salted PBKDF2-HMAC-SHA256 hash — never the raw PIN.
  Future<void> setPin(String pin) async {
    final trimmed = pin.trim();
    if (!_pinFormatRegex.hasMatch(trimmed)) {
      throw const ValidationException('PIN must be 4 to 6 digits.');
    }

    final salt = _randomBytes(16);
    final hash = await _derivePinHash(
      pin: trimmed,
      salt: salt,
      iterations: _defaultIterations,
    );

    final prefs = await _getPrefs();
    await prefs.setString(_keyPinSalt, base64Encode(salt));
    await prefs.setString(_keyPinHash, base64Encode(hash));
    await prefs.setInt(_keyPinIterations, _defaultIterations);
    await prefs.setBool(_keyPinEnabled, true);
  }

  Future<bool> verifyPin(String pin) async {
    final prefs = await _getPrefs();
    final enabled = prefs.getBool(_keyPinEnabled) ?? false;
    final saltB64 = prefs.getString(_keyPinSalt);
    final hashB64 = prefs.getString(_keyPinHash);
    if (!enabled || saltB64 == null || hashB64 == null) {
      return false;
    }

    final trimmed = pin.trim();
    if (!_pinFormatRegex.hasMatch(trimmed)) {
      return false;
    }

    final salt = base64Decode(saltB64);
    final expectedHash = base64Decode(hashB64);
    final iterations = prefs.getInt(_keyPinIterations) ?? _defaultIterations;

    final actualHash = await _derivePinHash(
      pin: trimmed,
      salt: salt,
      iterations: iterations,
    );

    return _constantTimeEquals(actualHash, expectedHash);
  }

  Future<void> disablePin() async {
    final prefs = await _getPrefs();
    await prefs.setBool(_keyPinEnabled, false);
    await prefs.setBool(_keyBiometricEnabled, false);
    await prefs.remove(_keyPinSalt);
    await prefs.remove(_keyPinHash);
    await prefs.remove(_keyPinIterations);
  }

  Future<void> setBiometricEnabled(bool enabled) async {
    final prefs = await _getPrefs();
    await prefs.setBool(_keyBiometricEnabled, enabled);
  }

  Future<bool> isBiometricAvailable() async {
    try {
      final supported = await _localAuth.isDeviceSupported();
      if (!supported) return false;
      final canCheck = await _localAuth.canCheckBiometrics;
      if (!canCheck) return false;
      final available = await _localAuth.getAvailableBiometrics();
      return available.isNotEmpty;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> authenticateWithBiometric(String localizedReason) async {
    try {
      final available = await isBiometricAvailable();
      if (!available) return false;
      return await _localAuth.authenticate(
        localizedReason: localizedReason,
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<List<int>> _derivePinHash({
    required String pin,
    required List<int> salt,
    required int iterations,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: salt,
    );
    return key.extractBytes();
  }

  List<int> _randomBytes(int length) {
    final rng = Random.secure();
    return List<int>.generate(length, (_) => rng.nextInt(256));
  }

  bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
