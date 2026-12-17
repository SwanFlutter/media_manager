import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_manager/media_manager.dart';
import 'package:media_manager/media_manager_pigeon.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockMediaManagerPlatform
    with MockPlatformInterfaceMixin
    implements MediaManagerPlatform {
  MediaType? lastType;
  List<String>? lastExtensions;
  int? lastPage;
  int? lastPageSize;
  int? lastWidth;
  int? lastHeight;
  String? lastPath;

  @override
  Future<String?> getPlatformVersion() => Future.value('42');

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
  }) async {
    lastType = type;
    lastExtensions = extensions;
    lastPage = page;
    lastPageSize = pageSize;
    return const [
      MediaItem(
        id: 1,
        uri: 'content://media/1',
        name: 'photo.jpg',
        size: 1024,
        dateModified: 1000,
        mediaType: 1,
        mimeType: 'image/jpeg',
      ),
    ];
  }

  @override
  Future<int> getMediaCount({
    MediaType type = MediaType.any,
    List<String> extensions = const [],
  }) async {
    lastType = type;
    lastExtensions = extensions;
    return 7;
  }

  @override
  Future<String?> getThumbnail({
    required String uriOrPath,
    int width = 256,
    int? height,
    int dateModified = 0,
    String kind = 'image',
  }) async {
    lastWidth = width;
    lastHeight = height ?? width;
    return '/cache/thumb.jpg';
  }

  @override
  Future<void> clearThumbnailCache() async {}

  @override
  Future<List<Map<String, String>>> getDirectories() async => const [
    {'name': 'DCIM', 'path': '/storage/emulated/0/DCIM'},
  ];

  @override
  Future<List<Map<String, dynamic>>> getDirectoryContents({
    required String path,
    int page = 0,
    int pageSize = 200,
  }) async {
    lastPath = path;
    lastPage = page;
    lastPageSize = pageSize;
    return const [
      {
        'name': 'a.jpg',
        'path': '/storage/emulated/0/DCIM/a.jpg',
        'isDirectory': false,
        'size': 10,
        'dateModified': 20,
        'extension': 'jpg',
      },
    ];
  }
}

class _ThrowingPlatform extends MockMediaManagerPlatform {
  @override
  Future<List<MediaItem>> getMediaPage({
    MediaType type = MediaType.any,
    List<String> extensions = const [],
    int page = 0,
    int pageSize = 100,
  }) {
    throw PlatformException(code: 'QUERY_ERROR', message: 'boom');
  }
}

void main() {
  final initialPlatform = MediaManagerPlatform.instance;

  test('PigeonMediaManager is the default instance', () {
    expect(initialPlatform, isInstanceOf<PigeonMediaManager>());
  });

  test('getPlatformVersion', () async {
    final mediaManagerPlugin = MediaManager();
    final fakePlatform = MockMediaManagerPlatform();
    MediaManagerPlatform.instance = fakePlatform;

    expect(await mediaManagerPlugin.getPlatformVersion(), '42');
  });

  test('getMediaPage forwards arguments and maps items', () async {
    final fakePlatform = MockMediaManagerPlatform();
    MediaManagerPlatform.instance = fakePlatform;
    const mm = MediaManager();

    final items = await mm.getMediaPage(
      type: MediaType.image,
      extensions: const ['jpg'],
      page: 2,
      pageSize: 30,
    );

    expect(fakePlatform.lastType, MediaType.image);
    expect(fakePlatform.lastExtensions, ['jpg']);
    expect(fakePlatform.lastPage, 2);
    expect(fakePlatform.lastPageSize, 30);
    expect(items, hasLength(1));
    expect(items.first.name, 'photo.jpg');
    expect(items.first.kind, 'image');
  });

  test('getArchiveFiles and getArchiveCount use MediaType.archive', () async {
    final fakePlatform = MockMediaManagerPlatform();
    MediaManagerPlatform.instance = fakePlatform;
    const mm = MediaManager();

    await mm.getArchiveFiles(extensions: const ['zip'], page: 1, pageSize: 10);
    expect(fakePlatform.lastType, MediaType.archive);
    expect(fakePlatform.lastExtensions, ['zip']);
    expect(fakePlatform.lastPage, 1);

    final count = await mm.getArchiveCount(extensions: const ['zip']);
    expect(count, 7);
    expect(fakePlatform.lastType, MediaType.archive);
  });

  test('getThumbnail defaults height to width', () async {
    final fakePlatform = MockMediaManagerPlatform();
    MediaManagerPlatform.instance = fakePlatform;
    const mm = MediaManager();

    final path = await mm.getThumbnail(uriOrPath: 'content://x', width: 128);
    expect(path, '/cache/thumb.jpg');
    expect(fakePlatform.lastWidth, 128);
    expect(fakePlatform.lastHeight, 128);
  });

  test('directory helpers forward arguments', () async {
    final fakePlatform = MockMediaManagerPlatform();
    MediaManagerPlatform.instance = fakePlatform;
    const mm = MediaManager();

    final dirs = await mm.getDirectories();
    expect(dirs.single['name'], 'DCIM');

    final entries = await mm.getDirectoryContents(
      path: '/storage/emulated/0/DCIM',
      page: 3,
      pageSize: 50,
    );
    expect(fakePlatform.lastPath, '/storage/emulated/0/DCIM');
    expect(fakePlatform.lastPage, 3);
    expect(fakePlatform.lastPageSize, 50);
    expect(entries.single['isDirectory'], isFalse);
    expect(entries.single['extension'], 'jpg');
  });

  test('PlatformException from the host is propagated unchanged', () async {
    MediaManagerPlatform.instance = _ThrowingPlatform();
    const mm = MediaManager();

    await expectLater(
      () => mm.getMediaPage(type: MediaType.image),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'QUERY_ERROR'),
      ),
    );
  });
}
