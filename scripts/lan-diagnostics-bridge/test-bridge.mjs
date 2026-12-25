import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { after, before, describe, it } from 'node:test';
import { fileURLToPath } from 'node:url';

import {
  ALLOWED_TOOLS,
  DiagnosticBridgeError,
  DiagnosticClient,
  computeDerFingerprintSha256,
  parsePairingUri,
  pinnedHttpsRequest,
} from './client.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const CLI_PATH = path.join(__dirname, 'cli.mjs');
const MCP_PATH = path.join(__dirname, 'mcp-server.mjs');

function generateSelfSignedCert(tmpDir, ip = '127.0.0.1') {
  const keyPath = path.join(tmpDir, 'key.pem');
  const certPath = path.join(tmpDir, 'cert.pem');
  execFileSync(
    'openssl',
    [
      'req',
      '-x509',
      '-newkey',
      'ec',
      '-pkeyopt',
      'ec_paramgen_curve:prime256v1',
      '-nodes',
      '-keyout',
      keyPath,
      '-out',
      certPath,
      '-days',
      '1',
      '-subj',
      '/CN=WhatMash Test',
      '-addext',
      `subjectAltName=IP:${ip}`,
    ],
    { stdio: 'pipe' },
  );
  const key = fs.readFileSync(keyPath, 'utf8');
  const certPem = fs.readFileSync(certPath, 'utf8');
  const x509 = new crypto.X509Certificate(certPem);
  const fingerprintSha256 = computeDerFingerprintSha256(x509.raw);
  return { key, certPem, fingerprintSha256 };
}

function startMockDiagnosticServer({ key, certPem }) {
  const allowedSet = new Set(ALLOWED_TOOLS);
  let state = {
    sessionId: 'test-session-1',
    pairingSecret: crypto.randomBytes(24).toString('base64url'),
    paired: false,
    sessionToken: null,
    requestsSeen: 0,
    lastAuthHeader: null,
  };

  const resetSession = () => {
    state = {
      sessionId: `sid-${crypto.randomBytes(8).toString('hex')}`,
      pairingSecret: crypto.randomBytes(24).toString('base64url'),
      paired: false,
      sessionToken: null,
      requestsSeen: 0,
      lastAuthHeader: null,
    };
    return state;
  };

  const server = https.createServer({ key, cert: certPem }, (req, res) => {
    state.requestsSeen += 1;
    state.lastAuthHeader = req.headers.authorization ?? null;

    const sendJson = (status, body) => {
      res.writeHead(status, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(body));
    };

    const url = new URL(req.url ?? '/', 'https://127.0.0.1');

    if (url.pathname === '/pair') {
      if (req.method !== 'POST') {
        sendJson(403, { error: 'forbidden_method' });
        return;
      }
      let raw = '';
      req.on('data', (chunk) => {
        raw += chunk;
      });
      req.on('end', () => {
        if (state.paired) {
          sendJson(401, { error: 'pairing_already_used' });
          return;
        }
        let body;
        try {
          body = JSON.parse(raw);
        } catch {
          sendJson(401, { error: 'invalid_payload' });
          return;
        }
        if (body.sessionId !== state.sessionId || body.pairingSecret !== state.pairingSecret) {
          sendJson(401, { error: 'invalid_credentials' });
          return;
        }
        state.paired = true;
        state.sessionToken = crypto.randomBytes(24).toString('base64url');
        sendJson(200, {
          sessionToken: state.sessionToken,
          expiresAt: new Date(Date.now() + 15 * 60_000).toISOString(),
          role: 'read_only',
          scopes: [],
        });
      });
      return;
    }

    if (url.pathname.startsWith('/api/v1/tools/')) {
      if (req.method !== 'GET') {
        sendJson(403, { error: 'read_only_violation' });
        return;
      }
      if (!state.sessionToken || req.headers.authorization !== `Bearer ${state.sessionToken}`) {
        sendJson(401, { error: 'unauthorized' });
        return;
      }
      const toolName = decodeURIComponent(url.pathname.slice('/api/v1/tools/'.length));
      if (!allowedSet.has(toolName)) {
        sendJson(403, { error: 'tool_not_allowed' });
        return;
      }
      sendJson(200, {
        tool: toolName,
        readOnly: true,
        data: { status: 'ok', mock: true, tool: toolName },
      });
      return;
    }

    sendJson(404, { error: 'not_found' });
  });

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({
        server,
        port: addr.port,
        getState: () => state,
        resetSession,
      });
    });
  });
}

function makePairingUri({ host = '127.0.0.1', port, fp, sid, secret }) {
  const u = new URL('whatmash-diag://v1');
  u.searchParams.set('host', host);
  u.searchParams.set('port', String(port));
  u.searchParams.set('fp', fp);
  u.searchParams.set('sid', sid);
  u.searchParams.set('secret', secret);
  return u.toString();
}

describe('WhatMash LAN Diagnostics Node.js Bridge', () => {
  let tmpDir;
  let cert;
  let mock;

  before(async () => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'whatmash-diag-bridge-'));
    cert = generateSelfSignedCert(tmpDir, '127.0.0.1');
    mock = await startMockDiagnosticServer(cert);
  });

  after(async () => {
    if (mock?.server) {
      await new Promise((resolve) => mock.server.close(resolve));
    }
    if (tmpDir) {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it('parses valid pairing URIs and rejects invalid/public URIs', () => {
    const validFp = 'a'.repeat(64);
    const parsed = parsePairingUri(
      makePairingUri({
        host: '192.168.1.50',
        port: 49152,
        fp: validFp.toUpperCase(),
        sid: 'sid-123',
        secret: 'sec-456',
      }),
    );
    assert.equal(parsed.host, '192.168.1.50');
    assert.equal(parsed.port, 49152);
    assert.equal(parsed.certFingerprintSha256, validFp);
    assert.equal(parsed.sessionId, 'sid-123');
    assert.equal(parsed.pairingSecret, 'sec-456');

    assert.throws(
      () => parsePairingUri(`http://127.0.0.1:4444?fp=${validFp}&sid=a&secret=b`),
      DiagnosticBridgeError,
    );
    assert.throws(
      () => parsePairingUri(makePairingUri({ host: '8.8.8.8', port: 4444, fp: validFp, sid: 'a', secret: 'b' })),
      /non-LAN host/,
    );
    assert.throws(
      () => parsePairingUri(makePairingUri({ host: '127.0.0.1', port: 4444, fp: 'deadbeef', sid: 'a', secret: 'b' })),
      /fingerprint/,
    );
  });

  it('rejects certificate fingerprint mismatch BEFORE sending any HTTP bytes', async () => {
    const state = mock.resetSession();
    const wrongFp = '0'.repeat(64);
    const uri = makePairingUri({
      port: mock.port,
      fp: wrongFp,
      sid: state.sessionId,
      secret: state.pairingSecret,
    });
    const client = new DiagnosticClient({ uri });

    await assert.rejects(
      () => client.pair(),
      (err) => err instanceof DiagnosticBridgeError && err.code === 'cert_pin_mismatch',
    );
    assert.equal(state.requestsSeen, 0, 'Server must not receive HTTP payload on pin mismatch');
    assert.equal(state.paired, false);
  });

  it('pairs once with valid pinned cert, rejects replay and invalid tokens, and calls all 11 tools', async () => {
    const state = mock.resetSession();
    const uri = makePairingUri({
      port: mock.port,
      fp: cert.fingerprintSha256,
      sid: state.sessionId,
      secret: state.pairingSecret,
    });

    const client = new DiagnosticClient({ uri, clientName: 'node-test' });
    const session = await client.pair();
    assert.equal(session.role, 'read_only');
    assert.equal(client.isPaired, true);

    // Replaying the one-time pairing secret must return 401.
    const replayRes = await pinnedHttpsRequest({
      host: '127.0.0.1',
      port: mock.port,
      method: 'POST',
      path: '/pair',
      body: { sessionId: state.sessionId, pairingSecret: state.pairingSecret },
      expectedFingerprintSha256: cert.fingerprintSha256,
    });
    assert.equal(replayRes.statusCode, 401);

    // Unauthorized token must return 401.
    const badTokenRes = await pinnedHttpsRequest({
      host: '127.0.0.1',
      port: mock.port,
      method: 'GET',
      path: '/api/v1/tools/get_app_health',
      headers: { Authorization: 'Bearer wrong-token' },
      expectedFingerprintSha256: cert.fingerprintSha256,
    });
    assert.equal(badTokenRes.statusCode, 401);

    // Non-allowlisted tool rejected client-side.
    await assert.rejects(
      () => client.callTool('exec_sql'),
      (err) => err instanceof DiagnosticBridgeError && err.code === 'tool_not_allowed',
    );

    // Non-allowlisted tool rejected server-side with 403.
    const forbiddenRes = await pinnedHttpsRequest({
      host: '127.0.0.1',
      port: mock.port,
      method: 'GET',
      path: '/api/v1/tools/exec_sql',
      headers: { Authorization: `Bearer ${client.sessionToken}` },
      expectedFingerprintSha256: cert.fingerprintSha256,
    });
    assert.equal(forbiddenRes.statusCode, 403);

    // All 11 allowlisted tools succeed.
    assert.equal(ALLOWED_TOOLS.length, 11);
    for (const toolName of ALLOWED_TOOLS) {
      const res = await client.callTool(toolName);
      assert.equal(res.tool, toolName);
      assert.equal(res.readOnly, true);
    }
  });

  it('CLI list-tools outputs exactly the 11 allowlisted tools', () => {
    const out = execFileSync(process.execPath, [CLI_PATH, 'list-tools'], {
      encoding: 'utf8',
    });
    const json = JSON.parse(out);
    assert.equal(json.count, 11);
    assert.deepEqual(
      json.tools.map((t) => t.name),
      ALLOWED_TOOLS,
    );
  });

  it('MCP stdio server handles initialize, tools/list (11 tools), tools/call, and rejects disallowed tools', async () => {
    const state = mock.resetSession();
    const uri = makePairingUri({
      port: mock.port,
      fp: cert.fingerprintSha256,
      sid: state.sessionId,
      secret: state.pairingSecret,
    });

    const child = spawn(process.execPath, [MCP_PATH], {
      env: { ...process.env, WHATMASH_DIAG_URI: uri },
      stdio: ['pipe', 'pipe', 'pipe'],
    });

    const rl = readline.createInterface({ input: child.stdout });
    const responses = [];
    const waiters = [];

    rl.on('line', (line) => {
      const msg = JSON.parse(line);
      if (waiters.length > 0) {
        const resolve = waiters.shift();
        resolve(msg);
      } else {
        responses.push(msg);
      }
    });

    const sendAndWait = (payload) => {
      const promise = new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`Timeout waiting for MCP response to ${payload.method}`)), 5000);
        waiters.push((msg) => {
          clearTimeout(timer);
          resolve(msg);
        });
      });
      child.stdin.write(`${JSON.stringify(payload)}\n`);
      return promise;
    };

    try {
      const initRes = await sendAndWait({ jsonrpc: '2.0', id: 1, method: 'initialize', params: {} });
      assert.equal(initRes.id, 1);
      assert.equal(initRes.result.serverInfo.name, 'whatmash-lan-diagnostics');

      // Notification must produce no response.
      child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' })}\n`);

      const listRes = await sendAndWait({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} });
      assert.equal(listRes.id, 2);
      assert.equal(listRes.result.tools.length, 11);
      assert.deepEqual(
        listRes.result.tools.map((t) => t.name),
        ALLOWED_TOOLS,
      );

      const callRes = await sendAndWait({
        jsonrpc: '2.0',
        id: 3,
        method: 'tools/call',
        params: { name: 'get_app_health', arguments: {} },
      });
      assert.equal(callRes.id, 3);
      assert.equal(callRes.result.isError, undefined);
      const parsedPayload = JSON.parse(callRes.result.content[0].text);
      assert.equal(parsedPayload.tool, 'get_app_health');
      assert.equal(parsedPayload.readOnly, true);

      const badCallRes = await sendAndWait({
        jsonrpc: '2.0',
        id: 4,
        method: 'tools/call',
        params: { name: 'drop_database', arguments: {} },
      });
      assert.equal(badCallRes.id, 4);
      assert.equal(badCallRes.result.isError, true);
      assert.equal(responses.length, 0);
    } finally {
      child.stdin.end();
      await new Promise((resolve) => child.once('exit', resolve));
    }
  });
});
