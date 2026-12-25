import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { ensureEd25519Keypair } from './keygen.mjs';

function makeTempEnv() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wm-keygen-test-'));
  const keysDir = path.join(dir, 'keys');
  const dartPubKeyPath = path.join(dir, 'update_public_key.dart');
  return { dir, keysDir, dartPubKeyPath, cleanup: () => fs.rmSync(dir, { recursive: true, force: true }) };
}

function writeDartKey(filePath, pubB64) {
  fs.writeFileSync(
    filePath,
    `class UpdatePublicKey {\n  static const String ed25519PublicKeyBase64 = '${pubB64}';\n}\n`,
    'utf8',
  );
}

test('1. clean bootstrap creates matching pair when --bootstrap-new-trust-root is passed', () => {
  const env = makeTempEnv();
  try {
    assert.throws(() =>
      ensureEd25519Keypair({ keysDir: env.keysDir, dartPubKeyPath: env.dartPubKeyPath, bootstrap: false }),
    );
    const res = ensureEd25519Keypair({
      keysDir: env.keysDir,
      dartPubKeyPath: env.dartPubKeyPath,
      bootstrap: true,
    });
    assert.equal(res.generated, true);
    assert.ok(fs.existsSync(path.join(env.keysDir, 'ed25519-private.pem')));
    assert.ok(fs.existsSync(path.join(env.keysDir, 'ed25519-public.b64')));
    assert.ok(fs.existsSync(env.dartPubKeyPath));
  } finally {
    env.cleanup();
  }
});

test('2. valid matching pair is reused without overwriting', () => {
  const env = makeTempEnv();
  try {
    const first = ensureEd25519Keypair({
      keysDir: env.keysDir,
      dartPubKeyPath: env.dartPubKeyPath,
      bootstrap: true,
    });
    const privBefore = fs.readFileSync(path.join(env.keysDir, 'ed25519-private.pem'), 'utf8');
    const second = ensureEd25519Keypair({
      keysDir: env.keysDir,
      dartPubKeyPath: env.dartPubKeyPath,
      bootstrap: false,
    });
    assert.equal(second.generated, false);
    assert.equal(second.pubB64, first.pubB64);
    assert.equal(fs.readFileSync(path.join(env.keysDir, 'ed25519-private.pem'), 'utf8'), privBefore);
  } finally {
    env.cleanup();
  }
});

test('3. private key missing fails closed and preserves public key', () => {
  const env = makeTempEnv();
  try {
    const first = ensureEd25519Keypair({
      keysDir: env.keysDir,
      dartPubKeyPath: env.dartPubKeyPath,
      bootstrap: true,
    });
    fs.unlinkSync(path.join(env.keysDir, 'ed25519-private.pem'));
    assert.throws(
      () => ensureEd25519Keypair({ keysDir: env.keysDir, dartPubKeyPath: env.dartPubKeyPath, bootstrap: true }),
      /missing .*ed25519-private\.pem/i,
    );
    assert.equal(fs.readFileSync(path.join(env.keysDir, 'ed25519-public.b64'), 'utf8').trim(), first.pubB64);
  } finally {
    env.cleanup();
  }
});

test('4. public key missing fails closed and preserves private key', () => {
  const env = makeTempEnv();
  try {
    ensureEd25519Keypair({
      keysDir: env.keysDir,
      dartPubKeyPath: env.dartPubKeyPath,
      bootstrap: true,
    });
    const privBefore = fs.readFileSync(path.join(env.keysDir, 'ed25519-private.pem'), 'utf8');
    fs.unlinkSync(path.join(env.keysDir, 'ed25519-public.b64'));
    assert.throws(
      () => ensureEd25519Keypair({ keysDir: env.keysDir, dartPubKeyPath: env.dartPubKeyPath, bootstrap: true }),
      /missing .*ed25519-public\.b64/i,
    );
    assert.equal(fs.readFileSync(path.join(env.keysDir, 'ed25519-private.pem'), 'utf8'), privBefore);
  } finally {
    env.cleanup();
  }
});

test('5. mismatched private/public pair fails closed', () => {
  const env = makeTempEnv();
  try {
    ensureEd25519Keypair({
      keysDir: env.keysDir,
      dartPubKeyPath: env.dartPubKeyPath,
      bootstrap: true,
    });
    const other = crypto.generateKeyPairSync('ed25519');
    const otherPubB64 = other.publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
    fs.writeFileSync(path.join(env.keysDir, 'ed25519-public.b64'), `${otherPubB64}\n`, 'utf8');
    assert.throws(
      () => ensureEd25519Keypair({ keysDir: env.keysDir, dartPubKeyPath: env.dartPubKeyPath }),
      /mismatch/i,
    );
  } finally {
    env.cleanup();
  }
});

test('6. both missing with embedded Dart trusted key refuses silent trust-root replacement', () => {
  const env = makeTempEnv();
  try {
    const existing = crypto.generateKeyPairSync('ed25519');
    const pubB64 = existing.publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
    writeDartKey(env.dartPubKeyPath, pubB64);
    assert.throws(
      () => ensureEd25519Keypair({ keysDir: env.keysDir, dartPubKeyPath: env.dartPubKeyPath, bootstrap: true }),
      /trust root|embedded|recover/i,
    );
  } finally {
    env.cleanup();
  }
});
