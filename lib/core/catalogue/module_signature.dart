import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models.dart';

/// Pinned ECDSA P-256 public key of the module catalogue publisher.
///
/// The publish script writes the public key into `repository.json` too, but
/// notes that clients must pin it: a key shipped in the same file as the
/// signature proves nothing. This is the key from the official
/// `kas021/Synthetiq-Modules` catalogue. If the publisher rotates the key, this
/// constant must be updated in a new app release.
const String kModuleSigningPublicKeyX =
    '2PfoNJ1JBBN_SiysTf8t3w2tcJy3WXqkrpAuN8HVucA';
const String kModuleSigningPublicKeyY =
    '-AI5LjTt8RR7WVzmB5Stg_usa_DAefxeZaxNN51jit0';

/// Pinned ECDSA P-256 public key of the max-modules repository
/// (maxlander2004/max-modules). Modules published there are signed with
/// the matching private key.
const String kMaxModulesPublicKeyX =
    '3fpKBjGpzEAbruobcjtF52l05_P1FVtRxzD7jWqfdPQ';
const String kMaxModulesPublicKeyY =
    'Nc5f8bxRZ7xG4BXU831iViwtb1_mjm_YTFt_p6M0xrQ';

/// Pinned ECDSA P-256 public key of the Vesper providers repository
/// (maxlander2004/vesper-providers). Modules published there are signed with
/// the matching private key, which lives only with the publisher.
const String kVesperProvidersPublicKeyX =
    'ru7yT5TwCq-I4AdYxMtYLJ7TH3-vnizVbvrzLMYRywY';
const String kVesperProvidersPublicKeyY =
    'NdKoLY4_lNcdlgYnxO3mwujBMy613yRPfW1coZeC0wg';

/// The exact text the catalogue publish step signs for one module.
///
/// Fields are joined with `\n`, in the same order as `build_repository.mjs`.
String moduleSignatureMessage(CatalogueModule module) {
  final release = module.release;
  return <String>[
    release.moduleId,
    release.version,
    release.moduleFamilyId ?? '',
    release.identity,
    release.identityNumber?.toString() ?? '',
    release.contentType,
    release.minAppVersion,
    module.repositoryPublishedAtMs.toString(),
    release.packagePath,
    release.sha256 ?? '',
  ].join('\n');
}

/// True when [module] carries a valid publisher signature over its release
/// fields, including the package checksum.
bool verifyModuleSignature(CatalogueModule module) {
  final signature = module.release.signature;
  if (signature == null || signature.trim().isEmpty) return false;
  if ((module.release.sha256 ?? '').trim().isEmpty) return false;
  final message = moduleSignatureMessage(module);
  // Accept modules signed by any of the three trusted catalogue keys.
  for (final (x, y) in const <(String, String)>[
    (kModuleSigningPublicKeyX, kModuleSigningPublicKeyY),
    (kVesperProvidersPublicKeyX, kVesperProvidersPublicKeyY),
    (kMaxModulesPublicKeyX, kMaxModulesPublicKeyY),
  ]) {
    if (verifyP256Signature(
      message: message,
      signatureBase64: signature,
      publicKeyX: x,
      publicKeyY: y,
    )) {
      return true;
    }
  }
  return false;
}

/// Verifies an ECDSA P-256 signature in IEEE P1363 format (r || s, 64 bytes)
/// over the SHA-256 of [message].
///
/// Implemented with [BigInt] so install does not need a new dependency.
bool verifyP256Signature({
  required String message,
  required String signatureBase64,
  required String publicKeyX,
  required String publicKeyY,
}) {
  try {
    final qx = _bigIntFromBase64Url(publicKeyX);
    final qy = _bigIntFromBase64Url(publicKeyY);
    if (qx == null || qy == null) return false;
    final publicPoint = _Point(qx, qy);
    if (!_isOnCurve(publicPoint)) return false;

    final signatureBytes = base64.decode(base64.normalize(signatureBase64));
    if (signatureBytes.length != 64) return false;
    final r = _bigIntFromBytes(signatureBytes.sublist(0, 32));
    final s = _bigIntFromBytes(signatureBytes.sublist(32, 64));
    if (r <= BigInt.zero || r >= _n) return false;
    if (s <= BigInt.zero || s >= _n) return false;

    final z = _bigIntFromBytes(sha256.convert(utf8.encode(message)).bytes);
    final w = s.modInverse(_n);
    final u1 = (z * w) % _n;
    final u2 = (r * w) % _n;

    final point = _add(_multiply(_generator, u1), _multiply(publicPoint, u2));
    if (point == null) return false;
    return (point.x % _n) == r;
  } on Object {
    return false;
  }
}

// NIST P-256 curve parameters.
final BigInt _p = BigInt.parse(
  'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
  radix: 16,
);
final BigInt _a = _p - BigInt.from(3);
final BigInt _b = BigInt.parse(
  '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b',
  radix: 16,
);
final BigInt _n = BigInt.parse(
  'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
  radix: 16,
);
final _Point _generator = _Point(
  BigInt.parse(
    '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
    radix: 16,
  ),
  BigInt.parse(
    '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
    radix: 16,
  ),
);

class _Point {
  const _Point(this.x, this.y);

  final BigInt x;
  final BigInt y;
}

bool _isOnCurve(_Point point) {
  if (point.x < BigInt.zero || point.x >= _p) return false;
  if (point.y < BigInt.zero || point.y >= _p) return false;
  final left = (point.y * point.y) % _p;
  final right =
      (point.x * point.x * point.x + _a * point.x + _b) % _p;
  return left == right;
}

/// Point addition with null as the point at infinity.
_Point? _add(_Point? p, _Point? q) {
  if (p == null) return q;
  if (q == null) return p;
  if (p.x == q.x) {
    if ((p.y + q.y) % _p == BigInt.zero) return null;
    return _double(p);
  }
  final slope =
      ((q.y - p.y) * (q.x - p.x).modInverse(_p)) % _p;
  final x = (slope * slope - p.x - q.x) % _p;
  final y = (slope * (p.x - x) - p.y) % _p;
  return _Point(x, y);
}

_Point? _double(_Point p) {
  if (p.y == BigInt.zero) return null;
  final slope = ((BigInt.from(3) * p.x * p.x + _a) *
          (BigInt.two * p.y).modInverse(_p)) %
      _p;
  final x = (slope * slope - BigInt.two * p.x) % _p;
  final y = (slope * (p.x - x) - p.y) % _p;
  return _Point(x, y);
}

_Point? _multiply(_Point point, BigInt scalar) {
  if (scalar <= BigInt.zero) return null;
  _Point? result;
  _Point? addend = point;
  var k = scalar;
  while (k > BigInt.zero) {
    if (k.isOdd) result = _add(result, addend);
    if (addend != null) addend = _double(addend);
    k = k >> 1;
  }
  return result;
}

BigInt? _bigIntFromBase64Url(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  final bytes = base64Url.decode(base64Url.normalize(trimmed));
  return _bigIntFromBytes(bytes);
}

BigInt _bigIntFromBytes(List<int> bytes) {
  var result = BigInt.zero;
  for (final byte in bytes) {
    result = (result << 8) | BigInt.from(byte);
  }
  return result;
}
