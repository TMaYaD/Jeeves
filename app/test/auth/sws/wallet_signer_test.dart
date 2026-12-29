/// The wallet signer where there is no wallet channel, as on Windows (issue
/// #1472): sign-in fails with a message the login screen can show, not with a
/// `MissingPluginException`.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/auth/sws/wallet_signer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const signer = MobileWalletAdapterSigner();
  final refusal = throwsA(isA<StateError>().having((error) => error.message,
      'message', 'Wallet sign-in works on Android only.'));

  test('asking for the public key is refused', () async {
    await expectLater(signer.getPublicKey(), refusal);
  });

  test('asking for a signature is refused', () async {
    await expectLater(signer.sign(Uint8List(4)), refusal);
  });
}
