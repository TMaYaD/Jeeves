import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:jeeves/services/auth_service.dart';

/// What the Linux storage plugin throws for a missing or locked keyring.
PlatformException keyringLocked() =>
    PlatformException(code: 'KeyringLocked', message: 'not for showing');

/// Secure storage behind a keyring that can be locked. While [locked], every
/// call throws as the Linux plugin does and changes nothing.
class LockableSecureStorage implements SecureStorage {
  final Map<String, String> entries = {};
  bool locked = false;
  int readCount = 0;

  void _open() {
    if (locked) throw keyringLocked();
  }

  @override
  Future<String?> read(String key) async {
    readCount++;
    _open();
    return entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _open();
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _open();
    entries.remove(key);
  }
}

/// A server that answers every request with a fresh session, and records what
/// reached it.
class SessionIssuingAdapter implements HttpClientAdapter {
  final List<String> requestedPaths = [];

  /// A token that names an account and does not expire during a test.
  static final String accessToken = 'header.'
      '${base64Url.encode(utf8.encode('{"sub":"keyring-user","exp":4102444800}'))}'
      '.signature';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestedPaths.add(options.path);
    return ResponseBody.fromString(
      jsonEncode({'access_token': accessToken, 'refresh_token': 'refresh'}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
