import 'diagnostic_error.dart';

/// Base exception class for WhatMash domain errors.
sealed class AppException implements Exception {
  const AppException(this.message, {this.code, this.diagnostic});

  final String message;
  final String? code;
  final AppDiagnosticError? diagnostic;

  @override
  String toString() => message;
}

class ValidationException extends AppException {
  const ValidationException(super.message, {super.code, super.diagnostic});
}

class CurrencyMismatchException extends AppException {
  const CurrencyMismatchException(
    super.message, {
    super.code,
    super.diagnostic,
  });
}

class DuplicateOperationException extends AppException {
  const DuplicateOperationException(
    super.message, {
    super.code,
    super.diagnostic,
  });
}

class ProtectedEntityException extends AppException {
  const ProtectedEntityException(super.message, {super.code, super.diagnostic});
}

class BackupException extends AppException {
  const BackupException(super.message, {super.code, super.diagnostic});
}
