#!/usr/bin/env node
import readline from 'node:readline';

import {
  ALLOWED_TOOLS,
  DiagnosticBridgeError,
  DiagnosticClient,
  TOOL_DEFINITIONS,
} from './client.mjs';

const SERVER_NAME = 'whatmash-lan-diagnostics';
const SERVER_VERSION = '1.0.0';
const PROTOCOL_VERSION = '2024-11-05';
const ALLOWED_TOOL_SET = new Set(ALLOWED_TOOLS);

/** @type {DiagnosticClient | null} */
let activeClient = null;
let pendingUri = process.env.WHATMASH_DIAG_URI ?? null;

function sendJsonRpc(message) {
  process.stdout.write(`${JSON.stringify(message)}\n`);
}

function sendResult(id, result) {
  sendJsonRpc({ jsonrpc: '2.0', id, result });
}

function sendError(id, code, message, data = undefined) {
  const error = { code, message };
  if (data !== undefined) error.data = data;
  sendJsonRpc({ jsonrpc: '2.0', id, error });
}

async function ensureClient(explicitUri = null) {
  if (explicitUri) {
    const client = new DiagnosticClient({
      uri: explicitUri,
      clientName: SERVER_NAME,
    });
    const session = await client.pair();
    activeClient = client;
    pendingUri = null;
    return session;
  }

  if (activeClient && activeClient.isPaired) {
    return null;
  }

  if (!pendingUri) {
    throw new DiagnosticBridgeError(
      'Not paired. Set WHATMASH_DIAG_URI env var or call the "pair" action with a whatmash-diag://v1 URI.',
      { code: 'not_paired' },
    );
  }

  const uri = pendingUri;
  pendingUri = null;
  const client = new DiagnosticClient({
    uri,
    clientName: SERVER_NAME,
  });
  await client.pair();
  activeClient = client;
  return null;
}

async function handleToolCall(name, args) {
  // Optional dynamic pairing support without expanding tools/list beyond the
  // 11 allowlisted read-only diagnostic tools.
  if (name === 'pair') {
    const uri = typeof args?.uri === 'string' ? args.uri : null;
    if (!uri) {
      return {
        isError: true,
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              error: 'invalid_params',
              message: 'Parameter "uri" (whatmash-diag://v1?...) is required.',
            }),
          },
        ],
      };
    }
    try {
      const session = await ensureClient(uri);
      return {
        content: [
          {
            type: 'text',
            text: JSON.stringify({ paired: true, ...session }, null, 2),
          },
        ],
      };
    } catch (err) {
      return {
        isError: true,
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              error: err instanceof DiagnosticBridgeError ? err.code : 'pairing_failed',
              message: err?.message ?? String(err),
            }),
          },
        ],
      };
    }
  }

  if (!ALLOWED_TOOL_SET.has(name)) {
    return {
      isError: true,
      content: [
        {
          type: 'text',
          text: JSON.stringify({
            error: 'tool_not_allowed',
            message: `Tool "${name}" is not on the 11-tool read-only allowlist.`,
          }),
        },
      ],
    };
  }

  try {
    await ensureClient();
    const result = await activeClient.callTool(name);
    return {
      content: [
        {
          type: 'text',
          text: JSON.stringify(result, null, 2),
        },
      ],
    };
  } catch (err) {
    return {
      isError: true,
      content: [
        {
          type: 'text',
          text: JSON.stringify({
            error: err instanceof DiagnosticBridgeError ? err.code : 'tool_call_failed',
            message: err?.message ?? String(err),
            ...(err?.statusCode ? { statusCode: err.statusCode } : {}),
          }),
        },
      ],
    };
  }
}

async function handleMessage(msg) {
  if (!msg || typeof msg !== 'object' || msg.jsonrpc !== '2.0') {
    sendError(null, -32600, 'Invalid JSON-RPC 2.0 request.');
    return;
  }

  const hasId = Object.prototype.hasOwnProperty.call(msg, 'id');
  const id = msg.id ?? null;
  const method = msg.method;

  if (typeof method !== 'string') {
    if (hasId) sendError(id, -32600, 'Missing or invalid method.');
    return;
  }

  // Notifications carry no id and expect no response.
  if (!hasId) {
    return;
  }

  switch (method) {
    case 'initialize':
      sendResult(id, {
        protocolVersion: PROTOCOL_VERSION,
        capabilities: {
          tools: {},
        },
        serverInfo: {
          name: SERVER_NAME,
          version: SERVER_VERSION,
        },
      });
      return;

    case 'ping':
      sendResult(id, {});
      return;

    case 'tools/list':
      sendResult(id, {
        tools: TOOL_DEFINITIONS.map((t) => ({
          name: t.name,
          description: t.description,
          inputSchema: t.inputSchema,
        })),
      });
      return;

    case 'tools/call': {
      const params = msg.params;
      if (!params || typeof params !== 'object' || typeof params.name !== 'string') {
        sendError(id, -32602, 'Invalid params: expected { name: string, arguments?: object }.');
        return;
      }
      const result = await handleToolCall(params.name, params.arguments ?? {});
      sendResult(id, result);
      return;
    }

    default:
      sendError(id, -32601, `Method not found: ${method}`);
  }
}

const rl = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
});

// Serialize message handling so pairing and subsequent calls never race.
let queue = Promise.resolve();
rl.on('line', (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;

  queue = queue
    .then(async () => {
      let msg;
      try {
        msg = JSON.parse(trimmed);
      } catch {
        sendError(null, -32700, 'Parse error: invalid JSON.');
        return;
      }
      await handleMessage(msg);
    })
    .catch((err) => {
      process.stderr.write(`[${SERVER_NAME}] Internal error: ${err?.message ?? err}\n`);
    });
});

rl.on('close', () => {
  queue.finally(() => process.exit(0));
});
