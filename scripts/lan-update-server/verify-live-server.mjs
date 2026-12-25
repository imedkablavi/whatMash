#!/usr/bin/env node
/**
 * Verifies a live WhatMash LAN update server end-to-end before reporting success.
 *
 * Checks performed:
 * 1. Connects to GET /status (enforcing SHA-256 DER TLS certificate pinning in HTTPS mode).
 * 2. Verifies HTTP 200 JSON from /status and expected server/channel metadata.
 * 3. Fetches GET /channels/<channel>/manifest.json over the same pinned transport.
 * 4. Verifies Ed25519 canonical signature against BOTH keys/ed25519-public.b64
 *    AND lib/core/updates/update_public_key.dart.
 * 5. Verifies packageId === 'com.whatmash.app', versionName, versionCode,
 *    apkFileSize, and sha256 against the local APK (and optional local manifest).
 * 6. Sends HEAD <manifest.apkEndpoint> and verifies HTTP 200 with matching Content-Length.
 */
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { detectPrimaryLanIpv4, readEmbeddedDartPublicKey } from './keygen.mjs';
import { sha256File, verifyPayloadEd25519 } from './sign-manifest.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const projectRoot = path.resolve(__dirname, '..', '..');
const defaultKeysDir = path.join(__dirname, 'keys');
const defaultDartPubKeyPath = path.join(
  projectRoot,
  'lib',
  'core',
  'updates',
  'update_public_key.dart',
);

const EXPECTED_PACKAGE_ID = 'com.whatmash.app';
const SHA256_HEX_REGEX = /^[0-9a-f]{64}$/;
const CHANNEL_REGEX = /^[a-zA-Z0-9_-]{1,32}$/;

function normalizePin(raw) {
  if (typeof raw !== 'string') return null;
  const clean = raw.replace(/[:\s]/g, '').trim().toLowerCase();
  return SHA256_HEX_REGEX.test(clean) ? clean : null;
}

function timingSafeHexEquals(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string') return false;
  if (!SHA256_HEX_REGEX.test(a) || !SHA256_HEX_REGEX.test(b)) return false;
  return crypto.timingSafeEqual(Buffer.from(a, 'hex'), Buffer.from(b, 'hex'));
}

function verifyPeerCertificatePin(socket, expectedPinHex) {
  const peerCert = socket?.getPeerCertificate?.(false);
  if (!peerCert || !Buffer.isBuffer(peerCert.raw) || peerCert.raw.length === 0) {
    throw new Error('TLS pinning failed: server presented no peer certificate DER bytes.');
  }
  const actualPinHex = crypto.createHash('sha256').update(peerCert.raw).digest('hex').toLowerCase();
  if (!timingSafeHexEquals(actualPinHex, expectedPinHex)) {
    throw new Error(
      `TLS pinning failed: peer cert SHA-256 (${actualPinHex}) does not match pinned (${expectedPinHex}).`,
    );
  }
  return actualPinHex;
}

function pinnedRequest({ host, port, pathname, method = 'GET', useHttp = false, expectedPinHex = null, timeoutMs = 5000 }) {
  return new Promise((resolve, reject) => {
    let settled = false;
    const finishErr = (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    };
    const finishOk = (value) => {
      if (settled) return;
      settled = true;
      resolve(value);
    };

    const transport = useHttp ? http : https;
    const reqOpts = {
      hostname: host,
      port,
      path: pathname,
      method,
      agent: false,
      timeout: timeoutMs,
      headers: {
        Accept: method === 'HEAD' ? '*/*' : 'application/json',
        Connection: 'close',
      },
    };

    if (!useHttp) {
      if (!expectedPinHex || !SHA256_HEX_REGEX.test(expectedPinHex)) {
        finishErr(new Error('Refusing unpinned HTTPS verification: missing valid SHA-256 TLS cert pin.'));
        return;
      }
      // Self-signed LAN cert: handshake proceeds, then strict raw-DER SHA-256 pin
      // verification runs via crypto.timingSafeEqual before any response is accepted.
      reqOpts.rejectUnauthorized = false;
    }

    const req = transport.request(reqOpts, (res) => {
      if (!useHttp) {
        try {
          verifyPeerCertificatePin(res.socket, expectedPinHex);
        } catch (err) {
          res.destroy();
          finishErr(err);
          return;
        }
      }

      if (method === 'HEAD') {
        res.resume();
        finishOk({
          statusCode: res.statusCode ?? 0,
          headers: res.headers,
          body: '',
        });
        return;
      }

      const chunks = [];
      let total = 0;
      const maxBytes = 1024 * 1024;
      res.on('data', (chunk) => {
        total += chunk.length;
        if (total > maxBytes) {
          res.destroy();
          finishErr(new Error(`Response for ${pathname} exceeded ${maxBytes} bytes.`));
          return;
        }
        chunks.push(chunk);
      });
      res.on('end', () => {
        finishOk({
          statusCode: res.statusCode ?? 0,
          headers: res.headers,
          body: Buffer.concat(chunks).toString('utf8'),
        });
      });
      res.on('error', finishErr);
    });

    if (!useHttp) {
      req.on('socket', (socket) => {
        socket.on('secureConnect', () => {
          try {
            verifyPeerCertificatePin(socket, expectedPinHex);
          } catch (err) {
            socket.destroy(err);
            finishErr(err);
          }
        });
      });
    }

    req.on('timeout', () => {
      req.destroy(new Error(`Request timed out after ${timeoutMs}ms: ${method} ${pathname}`));
    });
    req.on('error', finishErr);
    req.end();
  });
}

function buildSignedPayload(manifest) {
  return {
    apkEndpoint: manifest.apkEndpoint,
    apkFileSize: manifest.apkFileSize,
    apkFilename: manifest.apkFilename,
    channel: manifest.channel,
    changelog: manifest.changelog,
    dbSchemaVersion: manifest.dbSchemaVersion,
    minCompatibleVersionCode: manifest.minCompatibleVersionCode,
    packageId: manifest.packageId,
    releaseDate: manifest.releaseDate,
    sha256: manifest.sha256,
    versionCode: manifest.versionCode,
    versionName: manifest.versionName,
  };
}

function isSafeApkEndpoint(endpoint) {
  if (typeof endpoint !== 'string') return false;
  if (!endpoint.startsWith('/')) return false;
  if (endpoint.includes('..') || endpoint.includes('://') || endpoint.includes('\\') || endpoint.includes('\0')) {
    return false;
  }
  if (/[\s\x00-\x1f\x7f]/.test(endpoint)) return false;
  return true;
}

/**
 * Verifies a live LAN update server. Throws an Error on any check failure.
 */
export async function verifyLiveServer(options = {}) {
  const host = options.host || detectPrimaryLanIpv4();
  const port = Number(options.port ?? 8443);
  const channel = options.channel || 'lan_dev';
  const expectedVersionName = options.expectedVersionName ?? null;
  const expectedVersionCode =
    options.expectedVersionCode !== undefined && options.expectedVersionCode !== null
      ? Number(options.expectedVersionCode)
      : null;
  const apkPath = options.apkPath ? path.resolve(options.apkPath) : null;
  const localManifestPath = options.manifestPath ? path.resolve(options.manifestPath) : null;
  const keysDir = options.keysDir ? path.resolve(options.keysDir) : defaultKeysDir;
  const dartPubKeyPath = options.dartPubKeyPath
    ? path.resolve(options.dartPubKeyPath)
    : defaultDartPubKeyPath;
  const useHttp = Boolean(options.useHttp);
  const timeoutMs = Number(options.timeoutMs ?? 5000);

  if (!host) {
    throw new Error('Could not determine server host. Provide --host.');
  }
  if (!Number.isInteger(port) || port <= 0 || port > 65535) {
    throw new Error(`Invalid port: ${options.port}`);
  }
  if (!CHANNEL_REGEX.test(channel)) {
    throw new Error(`Invalid channel name: ${channel}`);
  }
  if (!Number.isInteger(timeoutMs) || timeoutMs <= 0) {
    throw new Error(`Invalid timeoutMs: ${options.timeoutMs}`);
  }

  let expectedPinHex = null;
  if (!useHttp) {
    const rawPin = options.tlsCertPinSha256
      ?? (() => {
        const pinPath = path.join(keysDir, 'lan-server-cert.sha256');
        if (!fs.existsSync(pinPath)) {
          throw new Error(`Missing TLS certificate pin file: ${pinPath}`);
        }
        return fs.readFileSync(pinPath, 'utf8');
      })();
    expectedPinHex = normalizePin(rawPin);
    if (!expectedPinHex) {
      throw new Error('TLS certificate SHA-256 pin is missing or invalid (must be 64 hex chars).');
    }
  }

  const pubKeyFilePath = path.join(keysDir, 'ed25519-public.b64');
  if (!fs.existsSync(pubKeyFilePath)) {
    throw new Error(`Missing Ed25519 public key file: ${pubKeyFilePath}`);
  }
  const filePubB64 = fs.readFileSync(pubKeyFilePath, 'utf8').trim();
  if (!filePubB64) {
    throw new Error(`Empty Ed25519 public key file: ${pubKeyFilePath}`);
  }

  const dartPubB64 = readEmbeddedDartPublicKey(dartPubKeyPath);
  if (!dartPubB64) {
    throw new Error(`Could not read embedded Ed25519 public key from: ${dartPubKeyPath}`);
  }
  if (filePubB64 !== dartPubB64) {
    throw new Error(
      `Ed25519 public key mismatch between ${pubKeyFilePath} (${filePubB64}) ` +
        `and ${dartPubKeyPath} (${dartPubB64}).`,
    );
  }

  // 1. Verify GET /status over pinned TLS (or explicit HTTP).
  const statusRes = await pinnedRequest({
    host,
    port,
    pathname: '/status',
    method: 'GET',
    useHttp,
    expectedPinHex,
    timeoutMs,
  });
  if (statusRes.statusCode !== 200) {
    throw new Error(`GET /status returned HTTP ${statusRes.statusCode} (expected 200).`);
  }
  let statusJson;
  try {
    statusJson = JSON.parse(statusRes.body);
  } catch (err) {
    throw new Error(`GET /status returned invalid JSON: ${err.message}`);
  }
  if (statusJson.service !== 'whatmash-lan-update-server') {
    throw new Error(`Unexpected /status service identifier: ${JSON.stringify(statusJson.service)}`);
  }
  const expectedProto = useHttp ? 'http' : 'https';
  if (statusJson.protocol !== expectedProto) {
    throw new Error(`Unexpected /status protocol '${statusJson.protocol}' (expected '${expectedProto}').`);
  }
  if (!useHttp && statusJson.certPinSha256) {
    const reportedPin = normalizePin(statusJson.certPinSha256);
    if (!reportedPin || !timingSafeHexEquals(reportedPin, expectedPinHex)) {
      throw new Error(
        `/status reported certPinSha256 '${statusJson.certPinSha256}' does not match pinned '${expectedPinHex}'.`,
      );
    }
  }
  if (!statusJson.channels || typeof statusJson.channels !== 'object' || !statusJson.channels[channel]) {
    throw new Error(`/status does not list channel '${channel}'.`);
  }

  // 2. Verify GET /channels/<channel>/manifest.json over pinned TLS.
  const manifestPath = `/channels/${channel}/manifest.json`;
  const manifestRes = await pinnedRequest({
    host,
    port,
    pathname: manifestPath,
    method: 'GET',
    useHttp,
    expectedPinHex,
    timeoutMs,
  });
  if (manifestRes.statusCode !== 200) {
    throw new Error(`GET ${manifestPath} returned HTTP ${manifestRes.statusCode} (expected 200).`);
  }
  let manifest;
  try {
    manifest = JSON.parse(manifestRes.body);
  } catch (err) {
    throw new Error(`GET ${manifestPath} returned invalid JSON: ${err.message}`);
  }

  // 3. Verify canonical Ed25519 signature against BOTH key file AND embedded Dart key.
  if (manifest.signatureAlgorithm !== 'Ed25519') {
    throw new Error(`Unsupported manifest signatureAlgorithm: ${manifest.signatureAlgorithm}`);
  }
  if (typeof manifest.signature !== 'string' || !manifest.signature.trim()) {
    throw new Error('Manifest signature is missing.');
  }
  const signedPayload = buildSignedPayload(manifest);
  const sigOkFile = verifyPayloadEd25519(signedPayload, manifest.signature, filePubB64);
  if (!sigOkFile) {
    throw new Error(`Manifest Ed25519 signature failed verification against ${pubKeyFilePath}.`);
  }
  const sigOkDart = verifyPayloadEd25519(signedPayload, manifest.signature, dartPubB64);
  if (!sigOkDart) {
    throw new Error(`Manifest Ed25519 signature failed verification against ${dartPubKeyPath}.`);
  }

  // 4. Verify packageId, channel, version, and local APK/manifest consistency.
  if (manifest.packageId !== EXPECTED_PACKAGE_ID) {
    throw new Error(
      `Manifest packageId '${manifest.packageId}' does not match '${EXPECTED_PACKAGE_ID}'.`,
    );
  }
  if (manifest.channel !== channel) {
    throw new Error(`Manifest channel '${manifest.channel}' does not match expected '${channel}'.`);
  }
  if (!Number.isInteger(manifest.versionCode) || manifest.versionCode <= 0) {
    throw new Error(`Manifest versionCode must be a positive integer (got ${manifest.versionCode}).`);
  }
  if (expectedVersionName !== null && manifest.versionName !== expectedVersionName) {
    throw new Error(
      `Manifest versionName '${manifest.versionName}' does not match expected '${expectedVersionName}'.`,
    );
  }
  if (expectedVersionCode !== null && manifest.versionCode !== expectedVersionCode) {
    throw new Error(
      `Manifest versionCode ${manifest.versionCode} does not match expected ${expectedVersionCode}.`,
    );
  }
  if (!Number.isInteger(manifest.apkFileSize) || manifest.apkFileSize <= 0) {
    throw new Error(`Manifest apkFileSize must be positive (got ${manifest.apkFileSize}).`);
  }
  if (typeof manifest.sha256 !== 'string' || !SHA256_HEX_REGEX.test(manifest.sha256.toLowerCase())) {
    throw new Error(`Manifest sha256 is invalid: '${manifest.sha256}'.`);
  }
  if (!isSafeApkEndpoint(manifest.apkEndpoint)) {
    throw new Error(`Manifest apkEndpoint is unsafe or invalid: '${manifest.apkEndpoint}'.`);
  }

  const statusChan = statusJson.channels[channel];
  if (
    statusChan.versionCode !== manifest.versionCode ||
    statusChan.versionName !== manifest.versionName ||
    statusChan.sha256?.toLowerCase() !== manifest.sha256.toLowerCase() ||
    statusChan.apkFileSize !== manifest.apkFileSize
  ) {
    throw new Error(`/status metadata for channel '${channel}' does not match served manifest.json.`);
  }

  if (localManifestPath) {
    if (!fs.existsSync(localManifestPath)) {
      throw new Error(`Local manifest file not found: ${localManifestPath}`);
    }
    const localManifest = JSON.parse(fs.readFileSync(localManifestPath, 'utf8'));
    if (
      localManifest.versionCode !== manifest.versionCode ||
      localManifest.versionName !== manifest.versionName ||
      localManifest.sha256?.toLowerCase() !== manifest.sha256.toLowerCase() ||
      localManifest.apkFileSize !== manifest.apkFileSize ||
      localManifest.signature !== manifest.signature
    ) {
      throw new Error(`Served manifest does not match local manifest at ${localManifestPath}.`);
    }
  }

  if (apkPath) {
    if (!fs.existsSync(apkPath)) {
      throw new Error(`Local APK file not found: ${apkPath}`);
    }
    const apkInfo = sha256File(apkPath);
    if (apkInfo.size !== manifest.apkFileSize) {
      throw new Error(
        `Manifest apkFileSize (${manifest.apkFileSize}) does not match local APK size (${apkInfo.size}).`,
      );
    }
    if (!timingSafeHexEquals(apkInfo.sha256.toLowerCase(), manifest.sha256.toLowerCase())) {
      throw new Error(
        `Manifest sha256 (${manifest.sha256}) does not match local APK sha256 (${apkInfo.sha256}).`,
      );
    }
  }

  // 5. Verify HEAD on manifest.apkEndpoint returns HTTP 200 and matching Content-Length.
  const headRes = await pinnedRequest({
    host,
    port,
    pathname: manifest.apkEndpoint,
    method: 'HEAD',
    useHttp,
    expectedPinHex,
    timeoutMs,
  });
  if (headRes.statusCode !== 200) {
    throw new Error(
      `HEAD ${manifest.apkEndpoint} returned HTTP ${headRes.statusCode} (expected 200).`,
    );
  }
  const contentLengthHeader = headRes.headers['content-length'];
  const contentLength = Number(contentLengthHeader);
  if (!Number.isFinite(contentLength) || contentLength !== manifest.apkFileSize) {
    throw new Error(
      `HEAD ${manifest.apkEndpoint} Content-Length (${contentLengthHeader}) does not match manifest apkFileSize (${manifest.apkFileSize}).`,
    );
  }

  const formattedHost = host.includes(':') && !host.startsWith('[') ? `[${host}]` : host;
  const baseUrl = `${expectedProto}://${formattedHost}:${port}`;
  return {
    ok: true,
    protocol: expectedProto,
    host,
    port,
    channel,
    statusUrl: `${baseUrl}/status`,
    manifestUrl: `${baseUrl}${manifestPath}`,
    apkUrl: `${baseUrl}${manifest.apkEndpoint}`,
    tlsCertPinSha256: expectedPinHex,
    versionName: manifest.versionName,
    versionCode: manifest.versionCode,
    apkFileSize: manifest.apkFileSize,
    sha256: manifest.sha256,
  };
}

function parseArgs(argv) {
  const opts = {};
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) throw new Error(`Missing value for ${flag}`);
      return argv[++i];
    };
    switch (flag) {
      case '--host':
        opts.host = next();
        break;
      case '--port':
        opts.port = Number(next());
        break;
      case '--channel':
        opts.channel = next();
        break;
      case '--expected-version-name':
        opts.expectedVersionName = next();
        break;
      case '--expected-version-code':
        opts.expectedVersionCode = Number(next());
        break;
      case '--apk':
        opts.apkPath = next();
        break;
      case '--manifest':
        opts.manifestPath = next();
        break;
      case '--keys-dir':
        opts.keysDir = next();
        break;
      case '--dart-pub-key':
        opts.dartPubKeyPath = next();
        break;
      case '--http':
        opts.useHttp = true;
        break;
      case '--timeout-ms':
        opts.timeoutMs = Number(next());
        break;
      default:
        throw new Error(`Unknown option: ${flag}`);
    }
  }
  return opts;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const result = await verifyLiveServer(opts);
  console.log(`Live LAN update server verified: ${result.versionName}+${result.versionCode} (${result.channel})`);
  console.log(`Status URL:   ${result.statusUrl}`);
  console.log(`Manifest URL: ${result.manifestUrl}`);
  console.log(`APK URL:      ${result.apkUrl} (${result.apkFileSize} bytes)`);
  if (result.tlsCertPinSha256) {
    console.log(`TLS pin:      ${result.tlsCertPinSha256}`);
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  main().catch((err) => {
    console.error(`Live server verification FAILED: ${err.message}`);
    process.exit(1);
  });
}
