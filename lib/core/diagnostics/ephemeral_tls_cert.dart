import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// Generated ephemeral self-signed ECDSA P-256 (prime256v1) TLS certificate
/// and PKCS#8 private key material for a single LAN diagnostic session.
class EphemeralTlsCert {
  const EphemeralTlsCert({
    required this.certDer,
    required this.certPem,
    required this.keyPem,
    required this.fingerprintSha256,
    required this.boundIp,
    required this.notBefore,
    required this.notAfter,
  });

  /// Raw DER bytes of the X.509 v3 certificate.
  final Uint8List certDer;

  /// PEM-encoded X.509 v3 certificate.
  final String certPem;

  /// PEM-encoded PKCS#8 private key.
  final String keyPem;

  /// Colonless lowercase hex SHA-256 digest of [certDer].
  final String fingerprintSha256;

  /// IP address included in the certificate's `subjectAltName` extension.
  final String boundIp;

  /// Certificate validity start timestamp (UTC).
  final DateTime notBefore;

  /// Certificate validity end timestamp (UTC).
  final DateTime notAfter;

  /// Builds a `dart:io` [SecurityContext] configured with this certificate and
  /// private key in memory (never written to disk).
  SecurityContext toSecurityContext() {
    final context = SecurityContext();
    context.useCertificateChainBytes(utf8.encode(certPem));
    context.usePrivateKeyBytes(utf8.encode(keyPem));
    return context;
  }

  /// Generates a fresh self-signed ECDSA P-256 X.509 v3 certificate and PKCS#8
  /// private key bound to [ipAddress] with a `subjectAltName` IP extension.
  static Future<EphemeralTlsCert> generate({
    required String ipAddress,
    Duration validity = const Duration(minutes: 15),
    String commonName = 'WhatMash LAN Diagnostics',
    DateTime? now,
  }) async {
    final parsedIp = InternetAddress.tryParse(ipAddress);
    if (parsedIp == null) {
      throw ArgumentError.value(ipAddress, 'ipAddress', 'Invalid IP address.');
    }

    final issuedAt = (now ?? DateTime.now()).toUtc();
    final notBefore = issuedAt.subtract(const Duration(minutes: 1));
    final notAfter = issuedAt.add(validity).add(const Duration(minutes: 1));

    final keyPair = _P256.generateKeyPair();
    final dBytes = _P256.bigIntToFixedBytes(keyPair.d, 32);
    final xBytes = _P256.bigIntToFixedBytes(keyPair.x, 32);
    final yBytes = _P256.bigIntToFixedBytes(keyPair.y, 32);

    // Uncompressed EC point: 0x04 || X || Y (65 bytes)
    final publicPoint = Uint8List(65);
    publicPoint[0] = 0x04;
    publicPoint.setRange(1, 33, xBytes);
    publicPoint.setRange(33, 65, yBytes);

    final serialBytes = _generatePositiveSerialNumber(16);

    final ecPublicKeyAlgId = _Asn1Der.sequence([
      _Asn1Der.oid(_oidEcPublicKey),
      _Asn1Der.oid(_oidPrime256v1),
    ]);

    final ecdsaSha256AlgId = _Asn1Der.sequence([
      _Asn1Der.oid(_oidEcdsaWithSha256),
    ]);

    final subjectPublicKeyInfo = _Asn1Der.sequence([
      ecPublicKeyAlgId,
      _Asn1Der.bitString(publicPoint),
    ]);

    final name = _buildCommonName(commonName);
    final validitySeq = _Asn1Der.sequence([
      _Asn1Der.x509Time(notBefore),
      _Asn1Der.x509Time(notAfter),
    ]);

    final extensions = _Asn1Der.sequence([
      // Basic Constraints: critical, cA=FALSE (RFC 5280 empty sequence default)
      _buildExtension(
        oid: _oidBasicConstraints,
        critical: true,
        value: _Asn1Der.sequence(const []),
      ),
      // Key Usage: critical, digitalSignature (bit 0)
      _buildExtension(
        oid: _oidKeyUsage,
        critical: true,
        value: _Asn1Der.bitString(
          Uint8List.fromList(const [0x80]),
          unusedBits: 7,
        ),
      ),
      // Extended Key Usage: id-kp-serverAuth
      _buildExtension(
        oid: _oidExtKeyUsage,
        critical: false,
        value: _Asn1Der.sequence([_Asn1Der.oid(_oidIdKpServerAuth)]),
      ),
      // Subject Alternative Name: IP address ([7] IMPLICIT OCTET STRING)
      _buildExtension(
        oid: _oidSubjectAltName,
        critical: false,
        value: _Asn1Der.sequence([_Asn1Der.tlv(0x87, parsedIp.rawAddress)]),
      ),
    ]);

    final tbsCertificate = _Asn1Der.sequence([
      // version [0] EXPLICIT INTEGER v3 (2)
      _Asn1Der.explicitTag(0, _Asn1Der.integerFromInt(2)),
      // serialNumber INTEGER
      _Asn1Der.integerFromUnsignedBytes(serialBytes),
      // signature AlgorithmIdentifier
      ecdsaSha256AlgId,
      // issuer Name
      name,
      // validity Validity
      validitySeq,
      // subject Name (self-signed)
      name,
      // subjectPublicKeyInfo
      subjectPublicKeyInfo,
      // extensions [3] EXPLICIT Extensions
      _Asn1Der.explicitTag(3, extensions),
    ]);

    final signatureRaw = _P256.signSha256(tbsCertificate, keyPair.d);
    final signatureDer = ecdsaSignatureToDer(signatureRaw);

    final certDer = _Asn1Der.sequence([
      tbsCertificate,
      ecdsaSha256AlgId,
      _Asn1Der.bitString(signatureDer),
    ]);

    // RFC 5915 ECPrivateKey wrapped inside RFC 5958 PKCS#8 PrivateKeyInfo.
    // `parameters [0]` is omitted inside ECPrivateKey per RFC 5958 because
    // prime256v1 is already specified in PrivateKeyInfo.privateKeyAlgorithm.
    final ecPrivateKey = _Asn1Der.sequence([
      _Asn1Der.integerFromInt(1),
      _Asn1Der.octetString(dBytes),
      _Asn1Der.explicitTag(1, _Asn1Der.bitString(publicPoint)),
    ]);

    final pkcs8PrivateKeyInfo = _Asn1Der.sequence([
      _Asn1Der.integerFromInt(0),
      ecPublicKeyAlgId,
      _Asn1Der.octetString(ecPrivateKey),
    ]);

    final certPem = _encodePem('CERTIFICATE', certDer);
    final keyPem = _encodePem('PRIVATE KEY', pkcs8PrivateKeyInfo);
    final fingerprintSha256 = crypto.sha256
        .convert(certDer)
        .toString()
        .toLowerCase();

    return EphemeralTlsCert(
      certDer: certDer,
      certPem: certPem,
      keyPem: keyPem,
      fingerprintSha256: fingerprintSha256,
      boundIp: parsedIp.address,
      notBefore: notBefore,
      notAfter: notAfter,
    );
  }

  /// Converts a P-256 ECDSA signature from IEEE P1363 raw format (`r || s`,
  /// 64 bytes) to ASN.1 DER `SEQUENCE { INTEGER r, INTEGER s }`.
  ///
  /// If [signatureBytes] is already a valid DER-encoded ECDSA signature
  /// sequence, returns a defensive copy unchanged.
  static Uint8List ecdsaSignatureToDer(List<int> signatureBytes) {
    if (signatureBytes.length == 64) {
      final r = signatureBytes.sublist(0, 32);
      final s = signatureBytes.sublist(32, 64);
      return _Asn1Der.sequence([
        _Asn1Der.integerFromUnsignedBytes(r),
        _Asn1Der.integerFromUnsignedBytes(s),
      ]);
    }
    if (_looksLikeDerEcdsaSignature(signatureBytes)) {
      return Uint8List.fromList(signatureBytes);
    }
    throw FormatException(
      'Unexpected ECDSA P-256 signature length: ${signatureBytes.length} bytes.',
    );
  }

  static bool _looksLikeDerEcdsaSignature(List<int> bytes) {
    if (bytes.length < 8 || bytes[0] != 0x30) return false;
    final lenInfo = _readDerLength(bytes, 1);
    if (lenInfo == null) return false;
    final (seqLen, offset) = lenInfo;
    if (offset + seqLen != bytes.length) return false;
    if (offset >= bytes.length || bytes[offset] != 0x02) return false;
    final rLenInfo = _readDerLength(bytes, offset + 1);
    if (rLenInfo == null) return false;
    final (rLen, rStart) = rLenInfo;
    final sTagIdx = rStart + rLen;
    if (sTagIdx >= bytes.length || bytes[sTagIdx] != 0x02) return false;
    final sLenInfo = _readDerLength(bytes, sTagIdx + 1);
    if (sLenInfo == null) return false;
    final (sLen, sStart) = sLenInfo;
    return sStart + sLen == bytes.length;
  }

  static (int, int)? _readDerLength(List<int> bytes, int offset) {
    if (offset >= bytes.length) return null;
    final first = bytes[offset];
    if ((first & 0x80) == 0) {
      return (first, offset + 1);
    }
    final numBytes = first & 0x7F;
    if (numBytes == 0 || offset + 1 + numBytes > bytes.length) return null;
    var length = 0;
    for (var i = 0; i < numBytes; i++) {
      length = (length << 8) | bytes[offset + 1 + i];
    }
    return (length, offset + 1 + numBytes);
  }

  static Uint8List _generatePositiveSerialNumber(int length) {
    final rng = Random.secure();
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = rng.nextInt(256);
    }
    // Ensure positive ASN.1 INTEGER with non-zero leading byte.
    bytes[0] = (bytes[0] & 0x7F) | 0x01;
    return bytes;
  }

  static Uint8List _buildCommonName(String commonName) {
    final rdn = _Asn1Der.set([
      _Asn1Der.sequence([
        _Asn1Der.oid(_oidCommonName),
        _Asn1Der.utf8String(commonName),
      ]),
    ]);
    return _Asn1Der.sequence([rdn]);
  }

  static Uint8List _buildExtension({
    required List<int> oid,
    required bool critical,
    required Uint8List value,
  }) {
    final children = <Uint8List>[
      _Asn1Der.oid(oid),
      if (critical) _Asn1Der.boolean(true),
      _Asn1Der.octetString(value),
    ];
    return _Asn1Der.sequence(children);
  }

  static String _encodePem(String label, Uint8List der) {
    final b64 = base64Encode(der);
    final buffer = StringBuffer()..writeln('-----BEGIN $label-----');
    for (var i = 0; i < b64.length; i += 64) {
      final end = min(i + 64, b64.length);
      buffer.writeln(b64.substring(i, end));
    }
    buffer.write('-----END $label-----');
    return buffer.toString();
  }

  // Standard DER-encoded OID value bytes (without tag/length wrapper).
  static const List<int> _oidEcPublicKey = [
    0x2A,
    0x86,
    0x48,
    0xCE,
    0x3D,
    0x02,
    0x01,
  ]; // 1.2.840.10045.2.1
  static const List<int> _oidPrime256v1 = [
    0x2A,
    0x86,
    0x48,
    0xCE,
    0x3D,
    0x03,
    0x01,
    0x07,
  ]; // 1.2.840.10045.3.1.7
  static const List<int> _oidEcdsaWithSha256 = [
    0x2A,
    0x86,
    0x48,
    0xCE,
    0x3D,
    0x04,
    0x03,
    0x02,
  ]; // 1.2.840.10045.4.3.2
  static const List<int> _oidCommonName = [0x55, 0x04, 0x03]; // 2.5.4.3
  static const List<int> _oidSubjectAltName = [0x55, 0x1D, 0x11]; // 2.5.29.17
  static const List<int> _oidBasicConstraints = [0x55, 0x1D, 0x13]; // 2.5.29.19
  static const List<int> _oidKeyUsage = [0x55, 0x1D, 0x0F]; // 2.5.29.15
  static const List<int> _oidExtKeyUsage = [0x55, 0x1D, 0x25]; // 2.5.29.37
  static const List<int> _oidIdKpServerAuth = [
    0x2B,
    0x06,
    0x01,
    0x05,
    0x05,
    0x07,
    0x03,
    0x01,
  ]; // 1.3.6.1.5.5.7.3.1
}

/// Minimal pure-Dart ASN.1 DER encoder for X.509 v3 and PKCS#8 structures.
class _Asn1Der {
  const _Asn1Der._();

  static Uint8List tlv(int tag, List<int> content) {
    final lenBytes = _encodeLength(content.length);
    final out = Uint8List(1 + lenBytes.length + content.length);
    out[0] = tag;
    out.setRange(1, 1 + lenBytes.length, lenBytes);
    out.setRange(1 + lenBytes.length, out.length, content);
    return out;
  }

  static Uint8List sequence(List<Uint8List> items) => tlv(0x30, _concat(items));

  static Uint8List set(List<Uint8List> items) => tlv(0x31, _concat(items));

  static Uint8List explicitTag(int tagNumber, Uint8List value) =>
      tlv(0xA0 | tagNumber, value);

  static Uint8List boolean(bool value) => tlv(0x01, [value ? 0xFF : 0x00]);

  static Uint8List oid(List<int> encodedValueBytes) =>
      tlv(0x06, encodedValueBytes);

  static Uint8List octetString(List<int> bytes) => tlv(0x04, bytes);

  static Uint8List bitString(List<int> bytes, {int unusedBits = 0}) {
    final content = Uint8List(bytes.length + 1);
    content[0] = unusedBits;
    content.setRange(1, content.length, bytes);
    return tlv(0x03, content);
  }

  static Uint8List utf8String(String value) => tlv(0x0C, utf8.encode(value));

  static Uint8List integerFromInt(int value) {
    if (value == 0) return tlv(0x02, const [0x00]);
    if (value < 0) {
      throw ArgumentError.value(
        value,
        'value',
        'Only non-negative ints supported.',
      );
    }
    final bytes = <int>[];
    var v = value;
    while (v > 0) {
      bytes.add(v & 0xFF);
      v >>= 8;
    }
    return integerFromUnsignedBytes(bytes.reversed.toList());
  }

  /// Encodes an unsigned big-endian integer in minimal two's-complement DER
  /// form: strips redundant leading zero bytes and prepends `0x00` if the MSB
  /// of the most significant remaining byte is set.
  static Uint8List integerFromUnsignedBytes(List<int> unsignedBigEndian) {
    var start = 0;
    while (start < unsignedBigEndian.length - 1 &&
        unsignedBigEndian[start] == 0) {
      start++;
    }
    final trimmed = unsignedBigEndian.isEmpty
        ? const <int>[0x00]
        : unsignedBigEndian.sublist(start);
    if ((trimmed[0] & 0x80) != 0) {
      final padded = Uint8List(trimmed.length + 1);
      padded[0] = 0x00;
      padded.setRange(1, padded.length, trimmed);
      return tlv(0x02, padded);
    }
    return tlv(0x02, trimmed);
  }

  static Uint8List x509Time(DateTime dateTime) {
    final utc = dateTime.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final mm = two(utc.month);
    final dd = two(utc.day);
    final hh = two(utc.hour);
    final mi = two(utc.minute);
    final ss = two(utc.second);
    if (utc.year >= 1950 && utc.year <= 2049) {
      final yy = two(utc.year % 100);
      return tlv(0x17, ascii.encode('$yy$mm$dd$hh$mi${ss}Z'));
    }
    final yyyy = utc.year.toString().padLeft(4, '0');
    return tlv(0x18, ascii.encode('$yyyy$mm$dd$hh$mi${ss}Z'));
  }

  static List<int> _encodeLength(int length) {
    if (length < 0x80) {
      return [length];
    }
    final bytes = <int>[];
    var v = length;
    while (v > 0) {
      bytes.add(v & 0xFF);
      v >>= 8;
    }
    final reversed = bytes.reversed.toList();
    return [0x80 | reversed.length, ...reversed];
  }

  static Uint8List _concat(List<Uint8List> items) {
    var total = 0;
    for (final item in items) {
      total += item.length;
    }
    final out = Uint8List(total);
    var offset = 0;
    for (final item in items) {
      out.setRange(offset, offset + item.length, item);
      offset += item.length;
    }
    return out;
  }
}

class _P256KeyPair {
  const _P256KeyPair({required this.d, required this.x, required this.y});

  final BigInt d;
  final BigInt x;
  final BigInt y;
}

class _JacobianPoint {
  const _JacobianPoint(this.x, this.y, this.z);

  final BigInt x;
  final BigInt y;
  final BigInt z;

  static final _JacobianPoint infinity = _JacobianPoint(
    BigInt.zero,
    BigInt.one,
    BigInt.zero,
  );

  bool get isInfinity => z == BigInt.zero;
}

/// Pure-Dart NIST P-256 (`prime256v1` / `secp256r1`) key generation and
/// RFC 6979 deterministic ECDSA-SHA256 signing. Works identically on Dart VM
/// and Android without requiring native cryptography plugins.
class _P256 {
  const _P256._();

  static final BigInt _p = BigInt.parse(
    'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
    radix: 16,
  );
  static final BigInt _n = BigInt.parse(
    'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
    radix: 16,
  );
  static final BigInt _halfN = _n >> 1;
  static final BigInt _gx = BigInt.parse(
    '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
    radix: 16,
  );
  static final BigInt _gy = BigInt.parse(
    '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
    radix: 16,
  );
  static final _JacobianPoint _g = _JacobianPoint(_gx, _gy, BigInt.one);

  static _P256KeyPair generateKeyPair() {
    final rng = Random.secure();
    while (true) {
      final candidate = _bytesToBigInt(_randomBytes(rng, 32));
      if (candidate >= BigInt.one && candidate < _n) {
        final (x, y) = _scalarMultiplyBase(candidate);
        return _P256KeyPair(d: candidate, x: x, y: y);
      }
    }
  }

  /// Signs [message] with ECDSA-SHA256 using RFC 6979 deterministic nonces and
  /// low-S normalization. Returns 64-byte IEEE P1363 raw `r || s`.
  static Uint8List signSha256(List<int> message, BigInt privateKey) {
    final digest = crypto.sha256.convert(message).bytes;
    final z = _bitsToInt(digest);
    final k = _generateRfc6979Nonce(privateKey, digest);

    final (rx, _) = _scalarMultiplyBase(k);
    final r = rx % _n;
    if (r == BigInt.zero) {
      throw StateError('Unexpected zero ECDSA r component.');
    }

    final kInv = k.modInverse(_n);
    var s = (kInv * ((z + r * privateKey) % _n)) % _n;
    if (s == BigInt.zero) {
      throw StateError('Unexpected zero ECDSA s component.');
    }
    if (s > _halfN) {
      s = _n - s;
    }

    final out = Uint8List(64);
    out.setRange(0, 32, bigIntToFixedBytes(r, 32));
    out.setRange(32, 64, bigIntToFixedBytes(s, 32));
    return out;
  }

  static BigInt _generateRfc6979Nonce(BigInt privateKey, List<int> h1) {
    final xOctets = bigIntToFixedBytes(privateKey, 32);
    final h1Octets = bigIntToFixedBytes(_bitsToInt(h1), 32);

    var v = Uint8List(32)..fillRange(0, 32, 0x01);
    var k = Uint8List(32);

    Uint8List hmac(List<int> key, List<int> data) =>
        Uint8List.fromList(crypto.Hmac(crypto.sha256, key).convert(data).bytes);

    k = hmac(k, [...v, 0x00, ...xOctets, ...h1Octets]);
    v = hmac(k, v);
    k = hmac(k, [...v, 0x01, ...xOctets, ...h1Octets]);
    v = hmac(k, v);

    while (true) {
      v = hmac(k, v);
      final candidate = _bytesToBigInt(v);
      if (candidate >= BigInt.one && candidate < _n) {
        // Also verify r != 0 and s != 0 per RFC 6979 §3.2(h)(3).
        final (rx, _) = _scalarMultiplyBase(candidate);
        final r = rx % _n;
        if (r != BigInt.zero) {
          final z = _bitsToInt(h1);
          final s =
              (candidate.modInverse(_n) * ((z + r * privateKey) % _n)) % _n;
          if (s != BigInt.zero) {
            return candidate;
          }
        }
      }
      k = hmac(k, [...v, 0x00]);
      v = hmac(k, v);
    }
  }

  static BigInt _bitsToInt(List<int> hashBytes) {
    return _bytesToBigInt(hashBytes) % _n;
  }

  static (BigInt, BigInt) _scalarMultiplyBase(BigInt scalar) {
    var r0 = _JacobianPoint.infinity;
    var r1 = _g;
    for (var i = 255; i >= 0; i--) {
      final bitSet = ((scalar >> i) & BigInt.one) == BigInt.one;
      if (bitSet) {
        r0 = _add(r0, r1);
        r1 = _double(r1);
      } else {
        r1 = _add(r0, r1);
        r0 = _double(r0);
      }
    }
    if (r0.isInfinity) {
      throw StateError('Scalar multiplication yielded point at infinity.');
    }
    final zInv = r0.z.modInverse(_p);
    final zInv2 = (zInv * zInv) % _p;
    final zInv3 = (zInv2 * zInv) % _p;
    final x = (r0.x * zInv2) % _p;
    final y = (r0.y * zInv3) % _p;
    return (x, y);
  }

  static _JacobianPoint _double(_JacobianPoint pt) {
    if (pt.isInfinity || pt.y == BigInt.zero) return _JacobianPoint.infinity;
    final delta = (pt.z * pt.z) % _p;
    final gamma = (pt.y * pt.y) % _p;
    final beta = (pt.x * gamma) % _p;
    final xMinusDelta = _modP(pt.x - delta);
    final xPlusDelta = (pt.x + delta) % _p;
    final alpha = (BigInt.from(3) * ((xMinusDelta * xPlusDelta) % _p)) % _p;
    final x3 = _modP(alpha * alpha - BigInt.from(8) * beta);
    final yPlusZ = pt.y + pt.z;
    final z3 = _modP(yPlusZ * yPlusZ - gamma - delta);
    final y3 = _modP(
      alpha * (BigInt.from(4) * beta - x3) - BigInt.from(8) * gamma * gamma,
    );
    return _JacobianPoint(x3, y3, z3);
  }

  static _JacobianPoint _add(_JacobianPoint a, _JacobianPoint b) {
    if (a.isInfinity) return b;
    if (b.isInfinity) return a;

    final z1z1 = (a.z * a.z) % _p;
    final z2z2 = (b.z * b.z) % _p;
    final u1 = (a.x * z2z2) % _p;
    final u2 = (b.x * z1z1) % _p;
    final s1 = (((a.y * b.z) % _p) * z2z2) % _p;
    final s2 = (((b.y * a.z) % _p) * z1z1) % _p;

    if (u1 == u2) {
      if (s1 == s2) return _double(a);
      return _JacobianPoint.infinity;
    }

    final h = _modP(u2 - u1);
    final i = (BigInt.from(4) * h * h) % _p;
    final j = (h * i) % _p;
    final r = (BigInt.two * _modP(s2 - s1)) % _p;
    final v = (u1 * i) % _p;
    final x3 = _modP(r * r - j - BigInt.two * v);
    final y3 = _modP(r * _modP(v - x3) - BigInt.two * s1 * j);
    final zSum = a.z + b.z;
    final z3 = (_modP(zSum * zSum - z1z1 - z2z2) * h) % _p;
    return _JacobianPoint(x3, y3, z3);
  }

  static BigInt _modP(BigInt v) {
    final r = v % _p;
    return r.isNegative ? r + _p : r;
  }

  static Uint8List _randomBytes(Random rng, int count) {
    final out = Uint8List(count);
    for (var i = 0; i < count; i++) {
      out[i] = rng.nextInt(256);
    }
    return out;
  }

  static BigInt _bytesToBigInt(List<int> bytes) {
    var result = BigInt.zero;
    for (final byte in bytes) {
      result = (result << 8) | BigInt.from(byte);
    }
    return result;
  }

  static Uint8List bigIntToFixedBytes(BigInt value, int width) {
    final out = Uint8List(width);
    var v = value;
    for (var i = width - 1; i >= 0 && v > BigInt.zero; i--) {
      out[i] = (v & BigInt.from(0xFF)).toInt();
      v >>= 8;
    }
    return out;
  }
}
