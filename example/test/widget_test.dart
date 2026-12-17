// Widget tests for the example app's Explorer tab.
//
// Uses a fake platform implementation so the navigation flow (enter folder →
// subfolder → back → back, plus system back) can be verified without a device.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_manager/media_manager.dart';
import 'package:media_manager_example/main.dart';

class _FakeMediaManager extends MediaManagerPlatform {
  @override
  Future<String?> getPlatformVersion() async => 'Test OS';

  @override
  Future<bool> hasStoragePermission() async => true;

  @override
  Future<bool> hasAllFilesAccess() async => true;

  @override
  Future<bool> requestStoragePermission() async => true;

  @override
  Future<void> openAllFilesAccessSettings() async {}

  @override
  Future<List<MediaItem>> getMediaPage({
    MediaType type = MediaType.any,
    List<String> extensions = const [],
    int page = 0,
    int pageSize = 100,
  }) async => const [];

  @override
  Future<int> getMediaCount({
    MediaType type = MediaType.any,
    List<String> extensions = const [],
  }) async => 0;

  @override
  Future<void> clearThumbnailCache() async {}

  static const root = '/storage/emulated/0';

  @override
  Future<List<Map<String, String>>> getDirectories() async => [
    {'name': 'Internal Storage', 'path': root},
    {'name': 'Download', 'path': '$root/Download'},
  ];

  @override
  Future<List<Map<String, dynamic>>> getDirectoryContents({
    required String path,
    int page = 0,
    int pageSize = 200,
  }) async {
    Map<String, dynamic> dir(String parent, String name) => {
      'name': name,
      'path': '$parent/$name',
      'isDirectory': true,
      'size': 0,
      'dateModified': 0,
      'extension': '',
    };
    Map<String, dynamic> file(String parent, String name) => {
      'name': name,
      'path': '$parent/$name',
      'isDirectory': false,
      'size': 1024,
      'dateModified': 0,
      'extension': 'txt',
    };

    switch (path) {
      case root:
        return [dir(root, 'Download'), dir(root, 'DCIM'), file(root, 'a.txt')];
      case '$root/Download':
        return [
          dir('$root/Download', 'Baham'),
          file('$root/Download', 'a.zip'),
        ];
      case '$root/Download/Baham':
        return [
          dir('$root/Download/Baham', 'Alpha'),
          dir('$root/Download/Baham', 'Beta'),
        ];
      default:
        return [];
    }
  }
}

void main() {
  setUp(() {
    MediaManagerPlatform.instance = _FakeMediaManager();
  });

  testWidgets(
    'Explorer: enter folders and navigate back with arrow and system back',
    (WidgetTester tester) async {
      await tester.pumpWidget(const MyApp());
      await tester.pumpAndSettle();

      // Root directory list.
      expect(find.text('Internal Storage'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      // Enter Download.
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(find.text('Baham'), findsOneWidget);
      expect(find.text('a.zip'), findsOneWidget);

      // Enter Baham.
      await tester.tap(find.text('Baham'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);

      // Back arrow: Baham -> Download.
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.text('Baham'), findsOneWidget);
      expect(find.text('a.zip'), findsOneWidget);
      expect(find.text('Alpha'), findsNothing);

      // Back arrow: Download (opened from the directory list) -> directory list.
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.text('Refresh Directories'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
      expect(find.text('Internal Storage'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      // Enter Internal Storage, then back at the storage root must return to the
      // directory list (must not climb to /storage/emulated).
      await tester.tap(find.text('Internal Storage'));
      await tester.pumpAndSettle();
      expect(find.text('DCIM'), findsOneWidget);
      expect(find.text('a.txt'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.text('Refresh Directories'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back), findsNothing);

      // Re-enter and verify the system back button walks up one level at a time.
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Baham'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('a.zip'), findsOneWidget);
      expect(find.text('Alpha'), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Refresh Directories'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
    },
  );
}
