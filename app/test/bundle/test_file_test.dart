import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/router.dart';

import 'test_file.dart';

/// Two files in one bundle: the first leaves the app's router elsewhere, and
/// the second still opens where a fresh process does.
void main() {
  Uri routerLocation() => appRouter.routeInformationProvider.value.uri;

  // Read while the tests are declared, before any test in this process runs.
  final freshProcessLocation = routerLocation();

  testFile('leaves the router on another route', () {
    test('moves the router', () {
      appRouter.go('/next');
      expect(routerLocation(), isNot(freshProcessLocation));
    });
  }, pluginChannelNames: const []);

  testFile('the file after it', () {
    test('starts on the location of a fresh process', () {
      expect(routerLocation(), freshProcessLocation);
    });
  }, pluginChannelNames: const []);
}
