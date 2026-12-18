import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// Makes every `Ed25519()` in the process remember what it has already
/// computed.
///
/// The pure-Dart Ed25519 is where most of a sync test's time goes: every
/// device verifies every op it pulls, so one signature is verified many
/// times over. Signing and verifying are deterministic in their bytes, so a
/// repeated question gets the answer the real algorithm gave the first time,
/// and each distinct key, message and signature still goes through it once.
void memoiseSignatures() {
  Cryptography.instance = _MemoisingCryptography();
}

class _MemoisingCryptography extends DartCryptography {
  final Ed25519 _ed25519 = _MemoisingEd25519();

  @override
  Ed25519 ed25519() => _ed25519;
}

class _MemoisingEd25519 extends DartEd25519 {
  final Map<String, Signature> _signatures = {};
  final Map<String, bool> _verdicts = {};

  @override
  Future<Signature> sign(
    List<int> message, {
    required KeyPair keyPair,
    PublicKey? publicKey,
  }) async {
    // Anything else is the real algorithm's to refuse.
    if (keyPair is! SimpleKeyPair) {
      return super.sign(message, keyPair: keyPair, publicKey: publicKey);
    }
    // The key's and message's bytes as they were asked about: the caller's
    // can change while this waits, and the answer kept must be the answer to
    // the key it is kept under.
    final asked = Uint8List.fromList(message);
    final pair = await keyPair.extract();
    final askedPair = SimpleKeyPairData(
      Uint8List.fromList(pair.bytes),
      publicKey: SimplePublicKey(
        Uint8List.fromList(pair.publicKey.bytes),
        type: pair.publicKey.type,
      ),
      type: pair.type,
    );
    final key = _key([askedPair.bytes, asked]);
    final signature = _signatures[key] ??=
        await super.sign(asked, keyPair: askedPair, publicKey: publicKey);
    // A copy each time, as the real algorithm gives: what one caller does to
    // its bytes is not the next caller's answer.
    final signer = signature.publicKey;
    return Signature(
      Uint8List.fromList(signature.bytes),
      publicKey: signer is SimplePublicKey
          ? SimplePublicKey(Uint8List.fromList(signer.bytes), type: signer.type)
          : signer,
    );
  }

  @override
  Future<bool> verify(
    List<int> message, {
    required Signature signature,
  }) async {
    final publicKey = signature.publicKey;
    // Anything else is the real algorithm's to refuse.
    if (publicKey is! SimplePublicKey) {
      return super.verify(message, signature: signature);
    }
    final asked = Uint8List.fromList(message);
    final askedSignature = Signature(
      Uint8List.fromList(signature.bytes),
      publicKey: SimplePublicKey(
        Uint8List.fromList(publicKey.bytes),
        type: publicKey.type,
      ),
    );
    final key = _key([publicKey.bytes, signature.bytes, asked]);
    return _verdicts[key] ??=
        await super.verify(asked, signature: askedSignature);
  }

  /// The parts' exact bytes, each behind its length, so that no two different
  /// questions share a key.
  static String _key(List<List<int>> parts) {
    final buffer = StringBuffer();
    for (final part in parts) {
      buffer
        ..write(part.length)
        ..write(':')
        ..write(String.fromCharCodes(Uint8List.fromList(part)));
    }
    return buffer.toString();
  }
}
