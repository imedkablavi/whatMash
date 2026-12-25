/// Base exception class for WhatMash domain errors.
sealed class AppException implements Exception {
  const AppException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

class ValidationException extends AppException {
  const ValidationException(super.message, {super.code});
}

class CurrencyMismatchException extends AppException {
  const CurrencyMismatchException(super.message, {super.code});
}

class DuplicateOperationException extends AppException {
  const DuplicateOperationException(super.message, {super.code});
}

class ProtectedEntityException extends AppException {
  const ProtectedEntityException(super.message, {super.code});
}

class BackupException extends AppException {
  const BackupException(super.message, {super.code});
}
