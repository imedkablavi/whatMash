#!/usr/bin/env node
/**
 * Lightweight, read-only, LAN-only WhatMash update server.
 *
 * Security guarantees:
 * - Binds strictly to an RFC-1918 LAN IPv4 (or loopback when explicitly requested).
 * - Refuses to bind to 0.0.0.0 or public Internet addresses.
 * - Accepts ONLY GET and HEAD requests (405 for everything else; never stores phone data).
 * - Never serves keys/, android/keystore/, hidden files, or parent-directory paths.
 * - Uses HTTPS by default with the local certificate in keys/ (optional --http).
 * - Announces _whatmash-update._tcp via avahi-publish when available on Linux.
 */
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { detectPrimaryLanIpv4, isPrivateLanIpv4 } from './keygen.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const defaultKeysDir = path.join(__dirname, 'keys');
const defaultDistDir = path.resolve(__dirname, '..', '..', 'dist', 'lan-updates');

function isAllowedBindHost(host) {
  if (host === '127.0.0.1' || host === '::1') return true;
  return isPrivateLanIpv4(host);
}

function parseArgs(argv) {
  const opts = {
    host: null,
    port: Number(process.env.WHATMASH_UPDATE_PORT || 8443),
    distDir: defaultDistDir,
    keysDir: defaultKeysDir,
    useHttp: false,
    noMdns: false,
    pidFile: null,
    serviceName: 'WhatMash LAN Updates',
  };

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
      case '--dist-dir':
        opts.distDir = path.resolve(next());
        break;
      case '--keys-dir':
        opts.keysDir = path.resolve(next());
        break;
      case '--http':
        opts.useHttp = true;
        break;
      case '--no-mdns':
        opts.noMdns = true;
        break;
      case '--pid-file':
        opts.pidFile = path.resolve(next());
        break;
      default:
        throw new Error(`Unknown option: ${flag}`);
    }
  }
  return opts;
}

function readChannelManifests(distDir) {
  const channelsDir = path.join(distDir, 'channels');
  const channels = {};
  if (!fs.existsSync(channelsDir)) return channels;
  for (const entry of fs.readdirSync(channelsDir, { withFileTypes: true })) {
    if (!entry.isDirectory() || entry.name.startsWith('.')) continue;
    const manifestPath = path.join(channelsDir, entry.name, 'manifest.json');
    if (fs.existsSync(manifestPath)) {
      try {
        const m = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
        channels[entry.name] = {
          packageId: m.packageId,
          versionName: m.versionName,
          versionCode: m.versionCode,
          releaseDate: m.releaseDate,
          apkFileSize: m.apkFileSize,
          sha256: m.sha256,
        };
      } catch {
        // Skip unreadable manifests.
      }
    }
  }
  return channels;
}

function safeJoinChannel(distDir, channel, filename) {
  if (!/^[a-zA-Z0-9_-]{1,32}$/.test(channel)) return null;
  if (!/^[a-zA-Z0-9._+-]{1,128}$/.test(filename)) return null;
  if (filename.startsWith('.') || filename.includes('..')) return null;

  const baseDir = path.resolve(distDir, 'channels', channel);
  const resolved = path.resolve(baseDir, filename);
  if (!resolved.startsWith(`${baseDir}${path.sep}`)) return null;
  return resolved;
}

function sendJson(res, status, body, method = 'GET') {
  const payload = JSON.stringify(body, null, 2);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(payload, 'utf8'),
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
  });
  if (method === 'HEAD') {
    res.end();
  } else {
    res.end(payload);
  }
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const host = opts.host || detectPrimaryLanIpv4();
  if (!host || !isAllowedBindHost(host)) {
    console.error(
      `Refusing to bind to '${host}'. Server must bind to an RFC-1918 LAN IPv4 or loopback address.`,
    );
    process.exit(1);
  }
  if (!Number.isInteger(opts.port) || opts.port < 0 || opts.port > 65535) {
    console.error(`Invalid port: ${opts.port}`);
    process.exit(1);
  }

  let certPinSha256 = null;
  let server;
  const proto = opts.useHttp ? 'http' : 'https';

  const requestHandler = (req, res) => {
    const method = req.method || 'GET';
    if (method !== 'GET' && method !== 'HEAD') {
      res.writeHead(405, {
        Allow: 'GET, HEAD',
        'Content-Type': 'application/json; charset=utf-8',
        'X-Content-Type-Options': 'nosniff',
      });
      res.end(JSON.stringify({ error: 'Method not allowed; server is read-only.' }));
      return;
    }

    let pathname;
    try {
      const parsed = new URL(req.url || '/', `${proto}://${host}`);
      pathname = decodeURIComponent(parsed.pathname);
    } catch {
      sendJson(res, 400, { error: 'Invalid request URL' }, method);
      return;
    }

    if (pathname.includes('\0') || pathname.includes('..') || pathname.includes('\\')) {
      sendJson(res, 404, { error: 'Not found' }, method);
      return;
    }

    if (pathname === '/status' || pathname === '/') {
      const channels = readChannelManifests(opts.distDir);
      sendJson(
        res,
        200,
        {
          service: 'whatmash-lan-update-server',
          protocol: proto,
          host,
          port: server.address().port,
          mdnsServiceType: '_whatmash-update._tcp.local',
          certPinSha256,
          channels,
        },
        method,
      );
      return;
    }

    // Convenience endpoint mapping to lan_dev manifest.
    if (pathname === '/manifest.json') {
      pathname = '/channels/lan_dev/manifest.json';
    }

    const match = pathname.match(/^\/channels\/([a-zA-Z0-9_-]+)\/([a-zA-Z0-9._+-]+)$/);
    if (!match) {
      sendJson(res, 404, { error: 'Not found' }, method);
      return;
    }

    const [, channel, filename] = match;
    if (filename !== 'manifest.json' && !filename.endsWith('.apk')) {
      sendJson(res, 404, { error: 'Not found' }, method);
      return;
    }

    const filePath = safeJoinChannel(opts.distDir, channel, filename);
    if (!filePath || !fs.existsSync(filePath) || !fs.statSync(filePath).isFile()) {
      sendJson(res, 404, { error: 'Artifact not found' }, method);
      return;
    }

    const stat = fs.statSync(filePath);
    const contentType = filename.endsWith('.apk')
      ? 'application/vnd.android.package-archive'
      : 'application/json; charset=utf-8';

    res.writeHead(200, {
      'Content-Type': contentType,
      'Content-Length': stat.size,
      'Cache-Control': 'no-store',
      'X-Content-Type-Options': 'nosniff',
      ...(filename.endsWith('.apk')
        ? { 'Content-Disposition': `attachment; filename="${filename}"` }
        : {}),
    });

    if (method === 'HEAD') {
      res.end();
      return;
    }

    const stream = fs.createReadStream(filePath);
    stream.on('error', () => {
      if (!res.headersSent) res.writeHead(500);
      res.end();
    });
    stream.pipe(res);
  };

  if (opts.useHttp) {
    server = http.createServer(requestHandler);
  } else {
    const keyPath = path.join(opts.keysDir, 'lan-server-key.pem');
    const certPath = path.join(opts.keysDir, 'lan-server-cert.pem');
    const pinPath = path.join(opts.keysDir, 'lan-server-cert.sha256');
    if (!fs.existsSync(keyPath) || !fs.existsSync(certPath)) {
      console.error('TLS certificate missing. Run node scripts/lan-update-server/keygen.mjs first.');
      process.exit(1);
    }
    certPinSha256 = fs.existsSync(pinPath)
      ? fs.readFileSync(pinPath, 'utf8').trim()
      : null;
    server = https.createServer(
      {
        key: fs.readFileSync(keyPath),
        cert: fs.readFileSync(certPath),
        minVersion: 'TLSv1.2',
      },
      requestHandler,
    );
  }

  let avahiProc = null;

  const cleanup = () => {
    if (avahiProc && !avahiProc.killed) {
      avahiProc.kill('SIGTERM');
    }
    if (opts.pidFile && fs.existsSync(opts.pidFile)) {
      try {
        fs.unlinkSync(opts.pidFile);
      } catch {
        // Ignore cleanup errors.
      }
    }
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 2000).unref();
  };

  process.on('SIGINT', cleanup);
  process.on('SIGTERM', cleanup);

  server.listen(opts.port, host, () => {
    const boundPort = server.address().port;
    if (opts.pidFile) {
      fs.mkdirSync(path.dirname(opts.pidFile), { recursive: true });
      fs.writeFileSync(opts.pidFile, `${process.pid}\n`, 'utf8');
    }

    const channels = readChannelManifests(opts.distDir);
    const lanDev = channels.lan_dev;
    console.log(
      `WhatMash LAN update server listening on ${proto}://${host}:${boundPort} (read-only)`,
    );
    if (certPinSha256) {
      console.log(`TLS cert SHA-256 pin: ${certPinSha256}`);
    }

    if (!opts.noMdns && host !== '127.0.0.1' && host !== '::1') {
      const txt = [
        'pkg=com.whatmash.app',
        'channel=lan_dev',
        `proto=${proto}`,
        ...(certPinSha256 ? [`cert_sha256=${certPinSha256}`] : []),
        ...(lanDev ? [`vcode=${lanDev.versionCode}`, `vname=${lanDev.versionName}`] : []),
      ];
      try {
        avahiProc = spawn(
          'avahi-publish',
          ['-s', opts.serviceName, '_whatmash-update._tcp', String(boundPort), ...txt],
          { stdio: 'ignore' },
        );
        avahiProc.on('error', () => {
          console.warn('avahi-publish unavailable; manual IP fallback remains available.');
        });
        console.log('mDNS announcing _whatmash-update._tcp.local');
      } catch {
        console.warn('Could not announce mDNS service; manual IP fallback remains available.');
      }
    }
  });
}

main();
