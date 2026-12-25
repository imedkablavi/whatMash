/// Standalone repeatable runner for WhatMash's Phase 5 performance & memory
/// profiling harness.
///
/// Exact benchmark command:
/// ```bash
/// flutter test test/performance_regression_test.dart --reporter expanded
/// ```
///
/// Run this script via:
/// ```bash
/// dart run tool/profile_audit.dart
/// ```
library;

import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  stdout.writeln('=== WhatMash Performance & Memory Profiling Harness ===');
  stdout.writeln(
    'Command: flutter test test/performance_regression_test.dart --reporter expanded',
  );
  stdout.writeln('');

  final process = await Process.start('flutter', const [
    'test',
    'test/performance_regression_test.dart',
    '--reporter',
    'expanded',
  ]);

  final metrics = <String>[];

  final stdoutSub = process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) {
        stdout.writeln(line);
        if (line.contains('[PERF]')) {
          metrics.add(line.substring(line.indexOf('[PERF]')).trim());
        }
      });

  final stderrSub = process.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(stderr.writeln);

  final exitCode = await process.exitCode;
  await stdoutSub.cancel();
  await stderrSub.cancel();

  stdout.writeln('');
  stdout.writeln('=== Extracted [PERF] Metrics (${metrics.length}) ===');
  for (final metric in metrics) {
    stdout.writeln(metric);
  }

  exit(exitCode);
}
