#!/usr/bin/env node
/**
 * Signs and atomically publishes a WhatMash LAN update manifest + APK artifact.
 *
 * Usage:
 *   node scripts/lan-update-server/sign-manifest.mjs \
 *     --apk build/app/outputs/flutter-apk/app-release.apk \
 *     --package-id com.whatmash.app \
 *     --version-name 1.2.0 \
 *     --version-code 3 \
 *     --channel lan_dev \
 *     --min-compat-code 1 \
 *     --db-schema-version 2 \
 *     --changelog "Added secure LAN auto-update system" \
 *     --out-dir dist/lan-updates
 */
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const defaultKeysDir = path.join(__dirname, 'keys');

/**
 * Deterministic canonical JSON matching Dart's ManifestVerifier.canonicalize().
 * Recursively sorts object keys lexicographically with no extra whitespace.
 */
export function canonicalJson(value) {
  if (value === null || typeof value !== 'object') {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    return `[${value.map(canonicalJson).join(',')}]`;
  }
  const keys = Object.keys(value).sort();
  const entries = keys.map((k) => `${JSON.stringify(k)}:${canonicalJson(value[k])}`);
  return `{${entries.join(',')}}`;
}

export function sha256File(filePath) {
  const hash = crypto.createHash('sha256');
  const data = fs.readFileSync(filePath);
  hash.update(data);
  return { sha256: hash.digest('hex'), size: data.length };
}

export function signPayloadEd25519(payloadObject, privateKeyPem) {
  const canonical = canonicalJson(payloadObject);
  const privateKey = crypto.createPrivateKey(privateKeyPem);
  const signature = crypto.sign(null, Buffer.from(canonical, 'utf8'), privateKey);
  return {
    canonical,
    signatureB64: signature.toString('base64'),
  };
}

export function verifyPayloadEd25519(payloadObject, signatureB64, rawPublicKeyB64) {
  const canonical = canonicalJson(payloadObject);
  const rawPub = Buffer.from(rawPublicKeyB64.trim(), 'base64');
  // Wrap raw 32-byte Ed25519 public key into DER SubjectPublicKeyInfo.
  const spkiPrefix = Buffer.from('302a300506032b6570032100', 'hex');
  const spkiDer = Buffer.concat([spkiPrefix, rawPub]);
  const publicKey = crypto.createPublicKey({ key: spkiDer, format: 'der', type: 'spki' });
  const sig = Buffer.from(signatureB64.trim(), 'base64');
  return crypto.verify(null, Buffer.from(canonical, 'utf8'), publicKey, sig);
}

function parseArgs(argv) {
  const opts = {
    channel: 'lan_dev',
    minCompatCode: 1,
    dbSchemaVersion: 2,
    changelog: 'WhatMash LAN update',
    outDir: path.resolve(__dirname, '..', '..', 'dist', 'lan-updates'),
    keysDir: defaultKeysDir,
    releaseDate: new Date().toISOString(),
  };

  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) throw new Error(`Missing value for ${flag}`);
      return argv[++i];
    };
    switch (flag) {
      case '--apk':
        opts.apk = next();
        break;
      case '--package-id':
        opts.packageId = next();
        break;
      case '--version-name':
        opts.versionName = next();
        break;
      case '--version-code':
        opts.versionCode = Number(next());
        break;
      case '--channel':
        opts.channel = next();
        break;
      case '--min-compat-code':
        opts.minCompatCode = Number(next());
        break;
      case '--db-schema-version':
        opts.dbSchemaVersion = Number(next());
        break;
      case '--changelog':
        opts.changelog = next();
        break;
      case '--out-dir':
        opts.outDir = path.resolve(next());
        break;
      case '--keys-dir':
        opts.keysDir = path.resolve(next());
        break;
      case '--release-date':
        opts.releaseDate = next();
        break;
      case '--private-key':
        opts.privateKeyPath = path.resolve(next());
        break;
      case '--public-key':
        opts.publicKeyPath = path.resolve(next());
        break;
      default:
        throw new Error(`Unknown option: ${flag}`);
    }
  }
  return opts;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (!opts.apk || !fs.existsSync(opts.apk)) {
    throw new Error(`APK file not found: ${opts.apk}`);
  }
  if (!opts.packageId || !opts.versionName || !Number.isInteger(opts.versionCode) || opts.versionCode <= 0) {
    throw new Error('Required: --package-id, --version-name, and positive integer --version-code');
  }
  if (!/^[a-zA-Z0-9_-]{1,32}$/.test(opts.channel)) {
    throw new Error(`Invalid channel name: ${opts.channel}`);
  }

  const privPath = opts.privateKeyPath || path.join(opts.keysDir, 'ed25519-private.pem');
  const pubPath = opts.publicKeyPath || path.join(opts.keysDir, 'ed25519-public.b64');
  if (!fs.existsSync(privPath) || !fs.existsSync(pubPath)) {
    throw new Error('Ed25519 keys missing. Run node scripts/lan-update-server/keygen.mjs first.');
  }

  const privateKeyPem = fs.readFileSync(privPath, 'utf8');
  const publicKeyB64 = fs.readFileSync(pubPath, 'utf8').trim();
  const { sha256, size } = sha256File(opts.apk);

  const apkFilename = `whatmash-${opts.versionName}+${opts.versionCode}.apk`;
  const apkEndpoint = `/channels/${opts.channel}/${apkFilename}`;

  const payload = {
    apkEndpoint,
    apkFileSize: size,
    apkFilename,
    channel: opts.channel,
    changelog: opts.changelog,
    dbSchemaVersion: opts.dbSchemaVersion,
    minCompatibleVersionCode: opts.minCompatCode,
    packageId: opts.packageId,
    releaseDate: opts.releaseDate,
    sha256,
    versionCode: opts.versionCode,
    versionName: opts.versionName,
  };

  const { signatureB64 } = signPayloadEd25519(payload, privateKeyPem);
  const ok = verifyPayloadEd25519(payload, signatureB64, publicKeyB64);
  if (!ok) {
    throw new Error('FATAL: Self-verification of Ed25519 manifest signature failed!');
  }

  const manifest = {
    ...payload,
    signatureAlgorithm: 'Ed25519',
    signature: signatureB64,
  };

  // Atomic publish: write to staging dir first, verify, then move into channel dir.
  const channelDir = path.join(opts.outDir, 'channels', opts.channel);
  const stagingDir = path.join(opts.outDir, '.staging', `${opts.channel}-${Date.now()}`);
  fs.mkdirSync(channelDir, { recursive: true });
  fs.mkdirSync(stagingDir, { recursive: true });

  const stagedApk = path.join(stagingDir, apkFilename);
  const stagedManifest = path.join(stagingDir, 'manifest.json');
  const finalApk = path.join(channelDir, apkFilename);
  const finalManifest = path.join(channelDir, 'manifest.json');

  try {
    fs.copyFileSync(opts.apk, stagedApk);
    const copiedCheck = sha256File(stagedApk);
    if (copiedCheck.sha256 !== sha256 || copiedCheck.size !== size) {
      throw new Error('Staged APK checksum mismatch!');
    }
    fs.writeFileSync(stagedManifest, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');

    fs.renameSync(stagedApk, finalApk);
    fs.renameSync(stagedManifest, finalManifest);
  } finally {
    fs.rmSync(stagingDir, { recursive: true, force: true });
  }

  // Also refresh top-level convenience copy for lan_dev only.
  if (opts.channel === 'lan_dev') {
    fs.copyFileSync(finalManifest, path.join(opts.outDir, 'manifest.json'));
  }

  console.log(`Published ${opts.packageId} ${opts.versionName}+${opts.versionCode} to channel '${opts.channel}'`);
  console.log(`APK:      ${finalApk} (${size} bytes)`);
  console.log(`SHA-256:  ${sha256}`);
  console.log(`Manifest: ${finalManifest} (Ed25519 signature verified)`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  main();
}
