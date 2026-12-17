import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_manager/media_manager.dart';
import 'package:media_manager/media_manager_pigeon.dart';
import 'package:media_manager/src/messages.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('getPlatformVersion', () async {
    final api = FakeMediaManagerPluginApi(platformVersion: '42');
    final plugin = PigeonMediaManager(api: api);

    expect(await plugin.getPlatformVersion(), '42');
  });

  test('getMediaPage normalizes extensions and clamps paging', () async {
    final api = FakeMediaManagerPluginApi(platformVersion: '42');
    final plugin = PigeonMediaManager(api: api);

    final items = await plugin.getMediaPage(
      type: MediaType.image,
      extensions: const ['.JPG', ' jpg ', 'png'],
      page: -3,
      pageSize: 9999,
    );

    expect(api.lastType, 'image');
    expect(api.lastExtensions, ['jpg', 'png']);
    expect(api.lastPage, 0);
    expect(api.lastPageSize, 500);
    expect(items, hasLength(1));
    expect(items.first.id, 11);
    expect(items.first.uri, 'content://media/11');
    expect(items.first.name, 'a.jpg');
    expect(items.first.size, 123);
    expect(items.first.dateModified, 456);
    expect(items.first.mediaType, 1);
    expect(items.first.mimeType, 'image/jpeg');
    expect(items.first.path, '/storage/a.jpg');
    expect(items.first.width, 640);
    expect(items.first.height, 480);
    expect(items.first.duration, 0);
    expect(items.first.kind, 'image');
  });

  test('getThumbnail defaults height to width and clamps size', () async {
    final api = FakeMediaManagerPluginApi(platformVersion: '42');
    final plugin = PigeonMediaManager(api: api);

    final path = await plugin.getThumbnail(uriOrPath: 'content://x', width: 0);
    expect(path, '/cache/thumb.jpg');
    expect(api.lastWidth, 256);
    expect(api.lastHeight, 256);
  });

  test('getDirectories maps to name/path maps', () async {
    final api = FakeMediaManagerPluginApi(platformVersion: '42');
    final plugin = PigeonMediaManager(api: api);

    final dirs = await plugin.getDirectories();
    expect(dirs, [
      {'name': 'DCIM', 'path': '/storage/emulated/0/DCIM'},
    ]);
  });

  test('getDirectoryContents maps entries and clamps paging', () async {
    final api = FakeMediaManagerPluginApi(platformVersion: '42');
    final plugin = PigeonMediaManager(api: api);

    final entries = await plugin.getDirectoryContents(
      path: '/storage/emulated/0/DCIM',
      page: -1,
      pageSize: 0,
    );

    expect(api.lastPath, '/storage/emulated/0/DCIM');
    expect(api.lastPage, 0);
    expect(api.lastPageSize, 1);
    expect(entries, [
      {
        'name': 'a.jpg',
        'path': '/storage/emulated/0/DCIM/a.jpg',
        'isDirectory': false,
        'size': 10,
        'dateModified': 20,
        'extension': 'jpg',
      },
    ]);
  });

  test('host PlatformException is propagated unchanged', () async {
    final api = FakeMediaManagerPluginApi(
      platformVersion: '42',
      failQuery: true,
    );
    final plugin = PigeonMediaManager(api: api);

    await expectLater(
      () => plugin.getMediaPage(type: MediaType.image),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'QUERY_ERROR'),
      ),
    );
  });
}

/// Fake implementation of the Pigeon API that returns pre-set responses.
class FakeMediaManagerPluginApi implements MediaManagerPluginApi {
  FakeMediaManagerPluginApi({
    required this.platformVersion,
    this.failQuery = false,
  });

  final String platformVersion;
  final bool failQuery;

  String? lastType;
  List<String>? lastExtensions;
  int? lastPage;
  int? lastPageSize;
  int? lastWidth;
  int? lastHeight;
  String? lastPath;

  @override
  Future<String> getPlatformVersion() async => platformVersion;

  @override
  Future<List<MediaItemData>> getMediaPage(
    String type,
    List<String> extensions,
    int page,
    int pageSize,
  ) async {
    if (failQuery) {
      throw PlatformException(code: 'QUERY_ERROR', message: 'boom');
    }
    lastType = type;
    lastExtensions = extensions;
    lastPage = page;
    lastPageSize = pageSize;
    return [
      MediaItemData(
        id: 11,
        uri: 'content://media/11',
        name: 'a.jpg',
        size: 123,
        dateModified: 456,
        mediaType: 1,
        mimeType: 'image/jpeg',
        path: '/storage/a.jpg',
        width: 640,
        height: 480,
        duration: 0,
      ),
    ];
  }

  @override
  Future<String?> getThumbnail(
    String uriOrPath,
    int width,
    int height,
    int dateModified,
    String kind,
  ) async {
    lastWidth = width;
    lastHeight = height;
    return '/cache/thumb.jpg';
  }

  @override
  Future<List<DirectoryData>> getDirectories() async => [
    DirectoryData(name: 'DCIM', path: '/storage/emulated/0/DCIM'),
  ];

  @override
  Future<List<DirectoryEntryData>> getDirectoryContents(
    String path,
    int page,
    int pageSize,
  ) async {
    lastPath = path;
    lastPage = page;
    lastPageSize = pageSize;
    return [
      DirectoryEntryData(
        name: 'a.jpg',
        path: '/storage/emulated/0/DCIM/a.jpg',
        isDirectory: false,
        size: 10,
        dateModified: 20,
        extension: 'jpg',
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
