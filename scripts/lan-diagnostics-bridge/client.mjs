import crypto from 'node:crypto';
import http from 'node:http';
import net from 'node:net';
import tls from 'node:tls';

/**
 * Strictly allowlisted non-PII, read-only diagnostic tools (11 total).
 * Mirrors `LanDiagnosticService.allowedTools` in Dart.
 */
export const TOOL_DEFINITIONS = Object.freeze([
  Object.freeze({
    name: 'get_app_health',
    description: 'Returns read-only app health, database connectivity, schema version, and diagnostic session uptime.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'get_app_version',
    description: 'Returns WhatMash app version, schema version, platform, and Dart runtime version.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'get_database_schema_status',
    description: 'Returns SQLite PRAGMA status, migration count, and table names (no row data).',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'run_database_integrity_check',
    description: 'Runs PRAGMA integrity_check and PRAGMA foreign_key_check (counts only, no user row IDs).',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'get_migration_status',
    description: 'Returns applied database migration versions, descriptions, and timestamps.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'get_entity_counts',
    description: 'Returns aggregate row counts across app tables with zero PII.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'get_masked_account_summary',
    description: 'Returns masked account summary (currency, ****suffix, opening/current minor, archived/reconciled flags). Zero bank names, account names, IBANs, or descriptions.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'get_latest_import_diagnostics',
    description: 'Returns latest statement import file diagnostics (format, parser, row count, chain mismatch count, provenance, status). Zero file names or descriptions.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'validate_statement_balance_chain',
    description: 'Returns per-file statement balance chain and reconciliation validation metrics with zero PII.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'get_duplicate_detection_report',
    description: 'Returns aggregate statement duplicate detection counts grouped by status and decision.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
  Object.freeze({
    name: 'export_redacted_diagnostic_bundle',
    description: 'Exports the combined non-PII diagnostic bundle. Includes redacted sample import rows only if the user explicitly opted in on the phone.',
    inputSchema: Object.freeze({ type: 'object', properties: {}, additionalProperties: false }),
  }),
]);

export const ALLOWED_TOOLS = Object.freeze(TOOL_DEFINITIONS.map((t) => t.name));
const ALLOWED_TOOL_SET = new Set(ALLOWED_TOOLS);
const FINGERPRINT_HEX_RE = /^[0-9a-f]{64}$/i;

export class DiagnosticBridgeError extends Error {
  constructor(message, { code = 'bridge_error', statusCode = null, body = null } = {}) {
    super(message);
    this.name = 'DiagnosticBridgeError';
    this.code = code;
    this.statusCode = statusCode;
    this.body = body;
  }
}

/**
 * Returns true if `ip` is an RFC-1918 private LAN IPv4 address.
 */
export function isRfc1918Ipv4(ip) {
  if (net.isIPv4(ip) !== true) return false;
  const parts = ip.split('.').map(Number);
  if (parts[0] === 10) return true;
  if (parts[0] === 172 && parts[1] >= 16 && parts[1] <= 31) return true;
  if (parts[0] === 192 && parts[1] === 168) return true;
  return false;
}

/**
 * Computes lowercase colonless SHA-256 hex digest of raw certificate DER bytes.
 */
export function computeDerFingerprintSha256(derBytes) {
  if (!Buffer.isBuffer(derBytes) || derBytes.length === 0) {
    throw new DiagnosticBridgeError('Peer certificate DER bytes are missing.', {
      code: 'missing_peer_cert',
    });
  }
  return crypto.createHash('sha256').update(derBytes).digest('hex').toLowerCase();
}

/**
 * Constant-time comparison of two 64-character hex SHA-256 fingerprints.
 */
export function timingSafeHexEqual(expectedHex, actualHex) {
  if (typeof expectedHex !== 'string' || typeof actualHex !== 'string') return false;
  if (!FINGERPRINT_HEX_RE.test(expectedHex) || !FINGERPRINT_HEX_RE.test(actualHex)) {
    return false;
  }
  const a = Buffer.from(expectedHex.toLowerCase(), 'hex');
  const b = Buffer.from(actualHex.toLowerCase(), 'hex');
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

/**
 * Parses and strictly validates a `whatmash-diag://v1?...` pairing URI.
 */
export function parsePairingUri(uriString, { allowLoopback = true } = {}) {
  if (typeof uriString !== 'string' || uriString.trim().length === 0) {
    throw new DiagnosticBridgeError('Pairing URI must be a non-empty string.', {
      code: 'invalid_uri',
    });
  }

  let parsed;
  try {
    parsed = new URL(uriString.trim());
  } catch {
    throw new DiagnosticBridgeError('Malformed pairing URI.', {
      code: 'invalid_uri',
    });
  }

  if (parsed.protocol !== 'whatmash-diag:' || parsed.hostname !== 'v1') {
    throw new DiagnosticBridgeError(
      'Pairing URI must use scheme and version "whatmash-diag://v1".',
      { code: 'invalid_uri' },
    );
  }

  const host = (parsed.searchParams.get('host') ?? '').trim();
  const portRaw = (parsed.searchParams.get('port') ?? '').trim();
  const fpRaw = (parsed.searchParams.get('fp') ?? '').trim().toLowerCase();
  const sessionId = (parsed.searchParams.get('sid') ?? '').trim();
  const pairingSecret = (parsed.searchParams.get('secret') ?? '').trim();

  if (!host || (!isRfc1918Ipv4(host) && !(allowLoopback && host === '127.0.0.1'))) {
    throw new DiagnosticBridgeError(
      `Refusing non-LAN host "${host || '(empty)'}". Only RFC-1918 IPv4 addresses (or 127.0.0.1 for local tests) are allowed.`,
      { code: 'invalid_host' },
    );
  }

  const port = Number(portRaw);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new DiagnosticBridgeError(`Invalid port "${portRaw}".`, {
      code: 'invalid_port',
    });
  }

  if (!FINGERPRINT_HEX_RE.test(fpRaw)) {
    throw new DiagnosticBridgeError(
      'Certificate fingerprint "fp" must be a 64-character colonless SHA-256 hex string.',
      { code: 'invalid_fingerprint' },
    );
  }

  if (!sessionId) {
    throw new DiagnosticBridgeError('Missing session ID "sid" in pairing URI.', {
      code: 'invalid_uri',
    });
  }

  if (!pairingSecret) {
    throw new DiagnosticBridgeError('Missing pairing secret "secret" in pairing URI.', {
      code: 'invalid_uri',
    });
  }

  return {
    host,
    port,
    certFingerprintSha256: fpRaw,
    sessionId,
    pairingSecret,
  };
}

/**
 * Establishes a TLS connection and verifies the peer certificate's raw DER
 * SHA-256 fingerprint BEFORE resolving. If pinning fails, the socket is
 * destroyed immediately before any HTTP headers or secrets can be sent.
 */
export function connectPinnedTls({
  host,
  port,
  expectedFingerprintSha256,
  timeoutMs = 10000,
}) {
  if (!FINGERPRINT_HEX_RE.test(expectedFingerprintSha256)) {
    return Promise.reject(
      new DiagnosticBridgeError('Expected SHA-256 fingerprint must be 64 hex chars.', {
        code: 'invalid_fingerprint',
      }),
    );
  }

  return new Promise((resolve, reject) => {
    let settled = false;
    const fail = (err) => {
      if (settled) return;
      settled = true;
      socket.destroy();
      reject(err);
    };

    // We intentionally disable CA trust verification here because the phone
    // generates an ephemeral self-signed certificate; we enforce exact raw DER
    // SHA-256 certificate pinning below before ANY HTTP bytes are written.
    const socket = tls.connect({
      host,
      port,
      servername: net.isIP(host) ? undefined : host,
      rejectUnauthorized: false,
      checkServerIdentity: () => undefined,
      minVersion: 'TLSv1.2',
    });

    socket.setTimeout(timeoutMs, () => {
      fail(
        new DiagnosticBridgeError(`TLS connection timed out after ${timeoutMs}ms.`, {
          code: 'tls_timeout',
        }),
      );
    });

    socket.once('error', (err) => {
      fail(
        new DiagnosticBridgeError(`TLS connection error: ${err.message}`, {
          code: 'tls_error',
        }),
      );
    });

    socket.once('secureConnect', () => {
      try {
        const peerCert = socket.getPeerCertificate(true);
        const actualFp = computeDerFingerprintSha256(peerCert?.raw);
        if (!timingSafeHexEqual(expectedFingerprintSha256, actualFp)) {
          fail(
            new DiagnosticBridgeError(
              `TLS certificate fingerprint mismatch! Expected ${expectedFingerprintSha256.toLowerCase()}, got ${actualFp}.`,
              { code: 'cert_pin_mismatch' },
            ),
          );
          return;
        }
        if (settled) return;
        settled = true;
        socket.removeAllListeners('error');
        socket.setTimeout(0);
        resolve(socket);
      } catch (err) {
        fail(err);
      }
    });
  });
}

/**
 * Performs a single HTTPS request over a strictly fingerprint-pinned TLS socket.
 * No HTTP request line, header, or body bytes leave the client until the peer
 * certificate DER SHA-256 matches `expectedFingerprintSha256`.
 */
export async function pinnedHttpsRequest({
  host,
  port,
  method = 'GET',
  path,
  headers = {},
  body = null,
  expectedFingerprintSha256,
  timeoutMs = 10000,
}) {
  const verifiedSocket = await connectPinnedTls({
    host,
    port,
    expectedFingerprintSha256,
    timeoutMs,
  });

  const payload =
    body === null || body === undefined
      ? null
      : Buffer.isBuffer(body)
        ? body
        : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body), 'utf8');

  const requestHeaders = {
    Accept: 'application/json',
    Connection: 'close',
    ...headers,
  };
  if (payload !== null) {
    requestHeaders['Content-Type'] = requestHeaders['Content-Type'] ?? 'application/json';
    requestHeaders['Content-Length'] = String(payload.length);
  }

  return new Promise((resolve, reject) => {
    let settled = false;
    const finishError = (err) => {
      if (settled) return;
      settled = true;
      verifiedSocket.destroy();
      reject(err);
    };

    // Use a single-use Agent returning the already-verified TLSSocket.
    // Note: in Node.js, passing `agent: false` ignores top-level `createConnection`
    // and opens a new plaintext socket! Wrapping it on an Agent ensures every
    // HTTP byte travels strictly over `verifiedSocket`.
    const singleUseAgent = new http.Agent({ keepAlive: false, maxSockets: 1 });
    singleUseAgent.createConnection = () => verifiedSocket;

    const req = http.request(
      {
        host,
        port,
        method,
        path,
        headers: requestHeaders,
        agent: singleUseAgent,
        timeout: timeoutMs,
      },
      (res) => {
        const chunks = [];
        let total = 0;
        const maxResponseBytes = 4 * 1024 * 1024;
        res.on('data', (chunk) => {
          total += chunk.length;
          if (total > maxResponseBytes) {
            req.destroy();
            finishError(
              new DiagnosticBridgeError('Response exceeded 4 MiB safety limit.', {
                code: 'response_too_large',
              }),
            );
            return;
          }
          chunks.push(chunk);
        });
        res.on('error', (err) => {
          finishError(
            new DiagnosticBridgeError(`Response error: ${err.message}`, {
              code: 'network_error',
            }),
          );
        });
        res.on('end', () => {
          if (settled) return;
          settled = true;
          const rawText = Buffer.concat(chunks).toString('utf8');
          let json = null;
          if (rawText.length > 0) {
            try {
              json = JSON.parse(rawText);
            } catch {
              json = null;
            }
          }
          resolve({
            statusCode: res.statusCode ?? 0,
            headers: res.headers,
            text: rawText,
            json,
          });
        });
      },
    );

    req.on('timeout', () => {
      req.destroy();
      finishError(
        new DiagnosticBridgeError(`Request timed out after ${timeoutMs}ms.`, {
          code: 'request_timeout',
        }),
      );
    });

    req.on('error', (err) => {
      finishError(
        new DiagnosticBridgeError(`HTTPS request failed: ${err.message}`, {
          code: 'network_error',
        }),
      );
    });

    if (payload !== null) {
      req.write(payload);
    }
    req.end();
  });
}

/**
 * Stateful, TLS-pinned, read-only diagnostic client for a single paired
 * WhatMash LAN diagnostic session.
 */
export class DiagnosticClient {
  constructor({ uri, clientName = 'whatmash-bridge', timeoutMs = 10000, allowLoopback = true }) {
    const parsed = parsePairingUri(uri, { allowLoopback });
    this.host = parsed.host;
    this.port = parsed.port;
    this.certFingerprintSha256 = parsed.certFingerprintSha256;
    this.sessionId = parsed.sessionId;
    this._pairingSecret = parsed.pairingSecret;
    this.clientName = clientName;
    this.timeoutMs = timeoutMs;

    this.sessionToken = null;
    this.expiresAt = null;
    this.role = null;
    this.scopes = [];
  }

  get isPaired() {
    return typeof this.sessionToken === 'string' && this.sessionToken.length > 0;
  }

  /**
   * Exchanges the one-time pairing secret for a read-only session bearer token.
   */
  async pair() {
    if (this.isPaired) {
      throw new DiagnosticBridgeError('Client is already paired with this session.', {
        code: 'already_paired',
      });
    }
    if (!this._pairingSecret) {
      throw new DiagnosticBridgeError('One-time pairing secret has already been consumed.', {
        code: 'pairing_consumed',
      });
    }

    const secret = this._pairingSecret;
    // Clear immediately so failed retries don't silently linger in memory.
    this._pairingSecret = null;

    const res = await pinnedHttpsRequest({
      host: this.host,
      port: this.port,
      method: 'POST',
      path: '/pair',
      body: {
        sessionId: this.sessionId,
        pairingSecret: secret,
        clientName: this.clientName,
      },
      expectedFingerprintSha256: this.certFingerprintSha256,
      timeoutMs: this.timeoutMs,
    });

    if (res.statusCode !== 200 || !res.json?.sessionToken) {
      const msg = res.json?.message ?? `Pairing failed with HTTP ${res.statusCode}.`;
      throw new DiagnosticBridgeError(msg, {
        code: res.json?.error ?? 'pairing_failed',
        statusCode: res.statusCode,
        body: res.json ?? res.text,
      });
    }

    this.sessionToken = res.json.sessionToken;
    this.expiresAt = res.json.expiresAt ?? null;
    this.role = res.json.role ?? 'read_only';
    this.scopes = Array.isArray(res.json.scopes) ? res.json.scopes : [];

    return {
      sessionId: this.sessionId,
      host: this.host,
      port: this.port,
      expiresAt: this.expiresAt,
      role: this.role,
      scopes: this.scopes,
    };
  }

  /**
   * Pairs once if not already paired, then returns session metadata.
   */
  async ensurePaired() {
    if (!this.isPaired) {
      await this.pair();
    }
  }

  /**
   * Calls one of the 11 allowlisted read-only diagnostic tools.
   */
  async callTool(toolName) {
    if (!ALLOWED_TOOL_SET.has(toolName)) {
      throw new DiagnosticBridgeError(
        `Tool "${toolName}" is not on the 11-tool read-only allowlist.`,
        { code: 'tool_not_allowed' },
      );
    }

    if (!this.isPaired) {
      throw new DiagnosticBridgeError('Client is not paired yet. Call pair() first.', {
        code: 'not_paired',
      });
    }

    const res = await pinnedHttpsRequest({
      host: this.host,
      port: this.port,
      method: 'GET',
      path: `/api/v1/tools/${encodeURIComponent(toolName)}`,
      headers: {
        Authorization: `Bearer ${this.sessionToken}`,
      },
      expectedFingerprintSha256: this.certFingerprintSha256,
      timeoutMs: this.timeoutMs,
    });

    if (res.statusCode !== 200) {
      const msg = res.json?.message ?? `Tool "${toolName}" failed with HTTP ${res.statusCode}.`;
      throw new DiagnosticBridgeError(msg, {
        code: res.json?.error ?? 'tool_call_failed',
        statusCode: res.statusCode,
        body: res.json ?? res.text,
      });
    }

    return res.json ?? res.text;
  }
}
