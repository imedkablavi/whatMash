import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawn } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { ensureEd25519Keypair, computeCertPinSha256 } from './keygen.mjs';
import { verifyLiveServer } from './verify-live-server.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const serverScript = path.join(__dirname, 'server.mjs');
const signScript = path.join(__dirname, 'sign-manifest.mjs');

function getFreePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address();
      srv.close(() => resolve(addr.port));
    });
    srv.on('error', reject);
  });
}

function makeFixtureEnv() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wm-srv-verify-'));
  const keysDir = path.join(dir, 'keys');
  const distDir = path.join(dir, 'dist');
  const dartPubKeyPath = path.join(dir, 'update_public_key.dart');
  const apkPath = path.join(dir, 'whatmash-2.1.1+8.apk');
  fs.mkdirSync(keysDir, { recursive: true });
  fs.mkdirSync(distDir, { recursive: true });
  fs.writeFileSync(apkPath, Buffer.alloc(4096, 0x55));

  ensureEd25519Keypair({ keysDir, dartPubKeyPath, bootstrap: true });

  const tlsKey = path.join(keysDir, 'lan-server-key.pem');
  const tlsCert = path.join(keysDir, 'lan-server-cert.pem');
  const tlsPin = path.join(keysDir, 'lan-server-cert.sha256');
  const extFile = path.join(dir, 'ext.cnf');
  fs.writeFileSync(
    extFile,
    '[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n[dn]\nCN=127.0.0.1\n[v3]\nsubjectAltName=IP:127.0.0.1\n',
  );
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', tlsKey, '-out', tlsCert, '-days', '1', '-config', extFile], { stdio: 'pipe' });
  const pin = computeCertPinSha256(tlsCert);
  fs.writeFileSync(tlsPin, `${pin}\n`);

  execFileSync('node', [
    signScript,
    '--apk', apkPath,
    '--package-id', 'com.whatmash.app',
    '--version-name', '2.1.1',
    '--version-code', '8',
    '--channel', 'lan_dev',
    '--min-compat-code', '1',
    '--db-schema-version', '6',
    '--changelog', 'verify test',
    '--out-dir', distDir,
    '--keys-dir', keysDir,
  ]);

  const manifestPath = path.join(distDir, 'channels', 'lan_dev', 'manifest.json');
  return {
    dir,
    keysDir,
    distDir,
    dartPubKeyPath,
    apkPath,
    manifestPath,
    cleanup: () => fs.rmSync(dir, { recursive: true, force: true }),
  };
}

async function startServer(env, port, extraArgs = []) {
  const proc = spawn(process.execPath, [
    serverScript,
    '--host', '127.0.0.1',
    '--port', String(port),
    '--dist-dir', env.distDir,
    '--keys-dir', env.keysDir,
    '--no-mdns',
    ...extraArgs,
  ]);
  await new Promise((r) => setTimeout(r, 300));
  return proc;
}

async function stopProc(proc) {
  if (!proc || proc.exitCode !== null) return;
  proc.kill('SIGTERM');
  await new Promise((resolve) => {
    proc.once('exit', resolve);
    setTimeout(() => {
      try { proc.kill('SIGKILL'); } catch {}
      resolve();
    }, 2000);
  });
}

test('1 & 8. successful HTTPS pinned startup verification and clean shutdown', async () => {
  const env = makeFixtureEnv();
  const port = await getFreePort();
  const proc = await startServer(env, port);
  try {
    const res = await verifyLiveServer({
      host: '127.0.0.1',
      port,
      channel: 'lan_dev',
      expectedVersionName: '2.1.1',
      expectedVersionCode: 8,
      apkPath: env.apkPath,
      manifestPath: env.manifestPath,
      keysDir: env.keysDir,
      dartPubKeyPath: env.dartPubKeyPath,
      timeoutMs: 3000,
    });
    assert.equal(res.ok, true);
    assert.equal(res.versionCode, 8);
  } finally {
    await stopProc(proc);
    env.cleanup();
  }
});

test('2. rejects occupied port when starting second server', async () => {
  const env = makeFixtureEnv();
  const port = await getFreePort();
  const p1 = await startServer(env, port);
  const p2 = await startServer(env, port);
  try {
    assert.equal(p1.exitCode, null);
    assert.notEqual(p2.exitCode, null);
    assert.notEqual(p2.exitCode, 0);
  } finally {
    await stopProc(p2);
    await stopProc(p1);
    env.cleanup();
  }
});

test('3. rejects invalid/mismatched TLS pin', async () => {
  const env = makeFixtureEnv();
  const port = await getFreePort();
  const proc = await startServer(env, port);
  try {
    fs.writeFileSync(path.join(env.keysDir, 'lan-server-cert.sha256'), `${'0'.repeat(64)}\n`);
    await assert.rejects(() =>
      verifyLiveServer({
        host: '127.0.0.1',
        port,
        channel: 'lan_dev',
        expectedVersionName: '2.1.1',
        expectedVersionCode: 8,
        apkPath: env.apkPath,
        manifestPath: env.manifestPath,
        keysDir: env.keysDir,
        dartPubKeyPath: env.dartPubKeyPath,
        timeoutMs: 2000,
      }),
    );
  } finally {
    await stopProc(proc);
    env.cleanup();
  }
});

test('4. fails when published APK is missing', async () => {
  const env = makeFixtureEnv();
  const port = await getFreePort();
  const proc = await startServer(env, port);
  try {
    fs.unlinkSync(path.join(env.distDir, 'channels', 'lan_dev', 'whatmash-2.1.1+8.apk'));
    await assert.rejects(() =>
      verifyLiveServer({
        host: '127.0.0.1',
        port,
        channel: 'lan_dev',
        expectedVersionName: '2.1.1',
        expectedVersionCode: 8,
        apkPath: env.apkPath,
        manifestPath: env.manifestPath,
        keysDir: env.keysDir,
        dartPubKeyPath: env.dartPubKeyPath,
        timeoutMs: 2000,
      }),
    );
  } finally {
    await stopProc(proc);
    env.cleanup();
  }
});

test('5. fails when manifest signature is tampered', async () => {
  const env = makeFixtureEnv();
  const port = await getFreePort();
  const proc = await startServer(env, port);
  try {
    const manifest = JSON.parse(fs.readFileSync(env.manifestPath, 'utf8'));
    manifest.changelog = 'TAMPERED';
    fs.writeFileSync(env.manifestPath, JSON.stringify(manifest));
    await assert.rejects(() =>
      verifyLiveServer({
        host: '127.0.0.1',
        port,
        channel: 'lan_dev',
        expectedVersionName: '2.1.1',
        expectedVersionCode: 8,
        apkPath: env.apkPath,
        manifestPath: env.manifestPath,
        keysDir: env.keysDir,
        dartPubKeyPath: env.dartPubKeyPath,
        timeoutMs: 2000,
      }),
    );
  } finally {
    await stopProc(proc);
    env.cleanup();
  }
});

test('6 & 7. fails cleanly when status endpoint is unreachable / server exited', async () => {
  const env = makeFixtureEnv();
  const port = await getFreePort();
  try {
    await assert.rejects(() =>
      verifyLiveServer({
        host: '127.0.0.1',
        port,
        channel: 'lan_dev',
        expectedVersionName: '2.1.1',
        expectedVersionCode: 8,
        apkPath: env.apkPath,
        manifestPath: env.manifestPath,
        keysDir: env.keysDir,
        dartPubKeyPath: env.dartPubKeyPath,
        timeoutMs: 1000,
      }),
    );
  } finally {
    env.cleanup();
  }
});
