/// The Folder tag type crosses the wire under its old spelling.
///
/// The app stores a Folder as `folder`. Every released build stores and reads
/// `project`, so the wire keeps `project` and only the two ends of the
/// translation move (ADR-0039: skew is permanent). These pin both directions,
/// for the Folder type and for every other value.
@TestOn('!browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/collection_codecs.dart';

void main() {
  group('wireFieldsFromLocal', () {
    test('a stored Folder travels as the wire spelling', () {
      expect(
        wireFieldsFromLocal(tagsCollection, {'type': 'folder'}),
        {'type': folderTagWireType},
      );
      expect(folderTagWireType, 'project');
    });

    test('another tag type travels unchanged', () {
      expect(
        wireFieldsFromLocal(tagsCollection, {'type': 'context'}),
        {'type': 'context'},
      );
    });

    test('another collection travels unchanged', () {
      expect(
        wireFieldsFromLocal(capturesCollection, {'type': 'folder'}),
        {'type': 'folder'},
      );
    });

    test('the other fields travel unchanged', () {
      expect(
        wireFieldsFromLocal(tagsCollection, {'name': 'Home', 'type': 'folder'}),
        {'name': 'Home', 'type': folderTagWireType},
      );
    });
  });

  group('localFieldsFromWire', () {
    test('the wire spelling is stored as a Folder', () {
      expect(
        localFieldsFromWire(tagsCollection, {'type': folderTagWireType}),
        {'type': 'folder'},
      );
    });

    test('a Folder that already arrived is stored as a Folder', () {
      expect(
        localFieldsFromWire(tagsCollection, {'type': 'folder'}),
        {'type': 'folder'},
      );
    });

    test('another tag type is stored unchanged', () {
      expect(
        localFieldsFromWire(tagsCollection, {'type': 'context'}),
        {'type': 'context'},
      );
    });

    test('another collection is stored unchanged', () {
      expect(
        localFieldsFromWire(capturesCollection, {'type': 'project'}),
        {'type': 'project'},
      );
    });

    test('the other fields are stored unchanged', () {
      expect(
        localFieldsFromWire(tagsCollection, {'name': 'Home', 'type': 'project'}),
        {'name': 'Home', 'type': 'folder'},
      );
    });
  });

  test('the maps that go in are not changed', () {
    final local = {'type': 'folder'};
    wireFieldsFromLocal(tagsCollection, local);
    expect(local, {'type': 'folder'});

    final wire = {'type': 'project'};
    localFieldsFromWire(tagsCollection, wire);
    expect(wire, {'type': 'project'});
  });
}
