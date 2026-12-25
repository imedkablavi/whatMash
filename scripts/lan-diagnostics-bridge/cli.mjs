#!/usr/bin/env node
import {
  ALLOWED_TOOLS,
  DiagnosticBridgeError,
  DiagnosticClient,
  TOOL_DEFINITIONS,
} from './client.mjs';

function printUsage() {
  process.stdout.write(
    [
      'WhatMash LAN Diagnostics CLI (read-only, TLS-pinned)',
      '',
      'Usage:',
      '  node cli.mjs list-tools',
      '  node cli.mjs pair --uri <whatmash-diag://v1?...> [--client-name <name>]',
      '  node cli.mjs --uri <whatmash-diag://v1?...> --tool <toolName> [--client-name <name>]',
      '',
      'Environment:',
      '  WHATMASH_DIAG_URI   Optional default pairing URI if --uri is omitted.',
      '',
      'Allowlisted tools (11):',
      ...ALLOWED_TOOLS.map((t) => `  - ${t}`),
      '',
    ].join('\n'),
  );
}

function parseArgs(argv) {
  const args = {
    command: null,
    uri: process.env.WHATMASH_DIAG_URI ?? null,
    tool: null,
    clientName: 'whatmash-cli',
    help: false,
  };

  for (let i = 0; i < argv.length; i++) {
    const token = argv[i];
    if (token === '--help' || token === '-h') {
      args.help = true;
    } else if (token === '--uri' && i + 1 < argv.length) {
      args.uri = argv[++i];
    } else if (token === '--tool' && i + 1 < argv.length) {
      args.tool = argv[++i];
    } else if (token === '--client-name' && i + 1 < argv.length) {
      args.clientName = argv[++i];
    } else if (token === '--command' && i + 1 < argv.length) {
      args.command = argv[++i];
    } else if (!token.startsWith('-') && args.command === null) {
      args.command = token;
    } else {
      throw new DiagnosticBridgeError(`Unknown or incomplete argument: "${token}"`, {
        code: 'invalid_args',
      });
    }
  }

  return args;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) {
    printUsage();
    return 0;
  }

  if (args.command === 'list-tools') {
    process.stdout.write(
      `${JSON.stringify(
        {
          count: TOOL_DEFINITIONS.length,
          tools: TOOL_DEFINITIONS.map((t) => ({
            name: t.name,
            description: t.description,
          })),
        },
        null,
        2,
      )}\n`,
    );
    return 0;
  }

  if (args.command === 'pair') {
    if (!args.uri) {
      process.stderr.write('Error: --uri (or WHATMASH_DIAG_URI) is required for pair.\n');
      return 2;
    }
    const client = new DiagnosticClient({
      uri: args.uri,
      clientName: args.clientName,
    });
    const session = await client.pair();
    process.stdout.write(`${JSON.stringify({ paired: true, ...session }, null, 2)}\n`);
    return 0;
  }

  if (args.tool) {
    if (!args.uri) {
      process.stderr.write('Error: --uri (or WHATMASH_DIAG_URI) is required with --tool.\n');
      return 2;
    }
    const client = new DiagnosticClient({
      uri: args.uri,
      clientName: args.clientName,
    });
    await client.pair();
    const result = await client.callTool(args.tool);
    process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
    return 0;
  }

  if (args.command !== null) {
    process.stderr.write(`Error: unknown command "${args.command}".\n`);
    printUsage();
    return 2;
  }

  printUsage();
  return 2;
}

main()
  .then((code) => {
    process.exitCode = code;
  })
  .catch((err) => {
    const payload = {
      error: err instanceof DiagnosticBridgeError ? err.code : 'unexpected_error',
      message: err?.message ?? String(err),
      ...(err?.statusCode ? { statusCode: err.statusCode } : {}),
    };
    process.stderr.write(`${JSON.stringify(payload)}\n`);
    process.exitCode = err instanceof DiagnosticBridgeError && err.code === 'invalid_args' ? 2 : 1;
  });
