import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/author_profile.dart';
import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import '../models/chapter_media.dart';
import '../models/chapter_summary.dart';
import '../models/book_comment.dart';
import '../models/chapter_ideas.dart';
import '../models/reader_video_match.dart';
import '../models/book_detail.dart';
import '../models/category_front.dart';
import '../models/comment_emoji.dart';
import '../models/comment_reply.dart';
import '../models/comment_time.dart';
import '../models/home_cell.dart';
import '../models/novel_filter.dart';
import '../models/rank.dart';
import '../models/search_discovery.dart';
import '../models/media_item.dart';
import '../models/library_backup.dart';
import '../models/shelf_identity.dart';
import '../src/rust/api.dart' as rust;
import 'api_client.dart';
import 'backend_transport.dart';
import 'chapter_text_formatter.dart';
import 'secure_key_provider.dart';
import 'shelf_store.dart';
import 'source_login.dart';
import 'backend_service.dart';

export '../models/novel_filter.dart'
    show
        NovelSearchFilter,
        NovelSearchFilterOption,
        matchesLocalNovelFilters,
        reconcileNovelFilterSelections,
        remoteNovelFilterSelections;

part 'novel_source_capabilities.dart';

class NovelPlugin {
  NovelPlugin.fromMetadata(Map<String, dynamic> data)
    : id = _text(data['sourceId']),
      name = _text(data['name']),
      version = _text(data['version']),
      publisher = _text(data['publisher']),
      usesNativeProtocol = data['protocol'] == 'native-v1',
      hasBookstoreFeed = data['bookstoreFeed'] == true,
      needsReimport = data['legacyPublisher'] == true,
      capabilities = _readCapabilities(data['capabilities']),
      channels = _readChannels(data['channels']),
      _loginSpec = data['login'],
      _bookShareUrl = _text(data['bookShareUrl']),
      searchFilters = parseNovelFilters(
        data['searchFilters'],
        native: data['protocol'] == 'native-v1',
      ),
      httpsHosts = Set.unmodifiable(
        data['httpsHosts'] is List
            ? (data['httpsHosts'] as List).whereType<String>()
            : const <String>[],
      );

  final String id;
  final String name;
  final String version;
  final String publisher;
  final bool usesNativeProtocol;
  final bool hasBookstoreFeed;
  bool get hasNativeCatalog => usesNativeProtocol && hasBookstoreFeed;
  final bool needsReimport;
  final Set<NovelCapability> capabilities;
  final List<NovelHomeChannel> channels;
  final List<NovelSearchFilter> searchFilters;
  final Set<String> httpsHosts;
  final Object? _loginSpec;
  final String _bookShareUrl;
  SourceLogin? get login => SourceLogin.parse(_loginSpec, httpsHosts);
  String get loginProfile => SourceLogin.profile(id, publisher);

  String? shareUrl(String bookId) {
    const placeholder = '{bookId}';
    if (!_bookShareUrl.contains(placeholder)) return null;
    final url = Uri.tryParse(
      _bookShareUrl.replaceAll(placeholder, Uri.encodeComponent(bookId)),
    );
    return url != null &&
            url.scheme == 'https' &&
            url.userInfo.isEmpty &&
            url.port == 443 &&
            httpsHosts.contains(url.host)
        ? url.toString()
        : null;
  }

  bool samePackage(NovelPlugin other) =>
      id == other.id &&
      version == other.version &&
      publisher == other.publisher &&
      needsReimport == other.needsReimport;
}

typedef NovelSearchPage = ({List<MediaItem> items, String? nextCursor});

typedef NovelCategoryResultsPage = ({
  List<MediaItem> items,
  String? nextCursor,
  List<NovelSearchFilter>? filters,
});

typedef NovelBookstorePage = ({
  List<MediaItem> items,
  int? nextOffset,
  String? sessionId,
  List<HomeCell> cells,
});

enum NovelBookstoreChannel { recommended, novels }

abstract class NovelSource {
  Future<NovelSearchPage> search(String query, {String? cursor});
  Future<MediaItem> book(String bookId);
  Future<List<Chapter>> directory(String bookId);
  Future<ChapterContent> chapter(String bookId, Chapter chapter);

  Future<BookDetail> detail(String bookId) async {
    final item = await book(bookId);
    return BookDetail(
      bookId: bookId,
      title: item.title,
      author: BookAuthor(name: item.author),
      abstract: item.intro,
      cover: item.cover,
      tags: item.categories,
      creationStatus: item.creationStatus,
      wordNumber: item.wordNumber,
      source: item.source,
    );
  }

  Future<List<List<Chapter>>> volumes(String bookId) async => [
    await directory(bookId),
  ];
  ApiClient? get fullApi => null;
  NovelSourceCapabilities get optional => const NovelSourceCapabilities();
  void close();
}

typedef NovelZipBridge =
    Future<Uint8List> Function(
      String action,
      Map<String, String> arguments,
      Uint8List archive,
    );

class NovelPluginRegistry extends ChangeNotifier {
  NovelPluginRegistry({
    this.supportsZipPackages = false,
    NovelZipBridge? bridge,
  }) : _bridge = bridge ?? _runNative;

  static final instance = NovelPluginRegistry(
    supportsZipPackages:
        Platform.isAndroid ||
        Platform.isIOS ||
        Platform.isWindows ||
        Platform.isMacOS ||
        Platform.isLinux,
  );
  static const _homeSourcePreference = 'home.novelSource';
  static const _pluginOrderPreference = 'novelPlugins.order';
  static const _maximumZipBytes = 16 * 1024 * 1024;

  final bool supportsZipPackages;
  final NovelZipBridge _bridge;
  final _packages = <String, NovelPlugin>{};
  final _sources = <String, NovelSource>{};
  Future<void>? _pendingLoad;
  bool _loaded = false;
  Future<void> _writes = Future.value();
  String? _homeSourceId;
  List<String> _pluginOrder = const [];
  List<String> _savedPluginOrder = const [];

  String? get selectedHomeSourceId => _homeSourceId;

  NovelPlugin? get homeSource {
    final id = _homeSourceId;
    return (id == null ? null : plugin(id)) ??
        _packages.values.where((package) => !package.needsReimport).firstOrNull;
  }

  Future<void> loadHomeSourcePreference() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = preferences.getString(_homeSourcePreference);
      if (_homeSourceId == null && saved != null) {
        _homeSourceId = saved;
        notifyListeners();
      }
    } catch (_) {
      // The in-memory selection is usable without preferences.
    }
  }

  void selectHomeSource(String id) {
    if (plugin(id) == null || _homeSourceId == id) return;
    _homeSourceId = id;
    notifyListeners();
    unawaited(_saveHomeSource(id));
  }

  Future<void> _saveHomeSource(String id) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (_homeSourceId == id) {
        await preferences.setString(_homeSourcePreference, id);
      }
    } catch (_) {
      // The in-memory selection is already shared with the home page.
    }
  }

  List<NovelPlugin> get installedPlugins {
    final remaining = Map.of(_packages);
    return [
      for (final id in _pluginOrder) ?remaining.remove(id),
      ...remaining.values.where((package) => !package.needsReimport),
      ...remaining.values.where((package) => package.needsReimport),
    ];
  }

  List<NovelPlugin> get plugins => [
    for (final package in installedPlugins)
      if (!package.needsReimport) package,
  ];
  List<NovelPlugin> get legacyPlugins => [
    for (final package in installedPlugins)
      if (package.needsReimport) package,
  ];
  NovelPlugin? plugin(String id) {
    final package = _packages[id];
    if (package?.needsReimport == true) return null;
    return package ?? (id == 'catalog' ? catalogPlugin : null);
  }

  Future<void> load() async {
    if (_loaded || !supportsZipPackages) return;
    final pending = _pendingLoad ??= _refresh();
    try {
      await pending;
    } finally {
      if (identical(_pendingLoad, pending)) _pendingLoad = null;
    }
  }

  Future<void> _refresh() async {
    final rows = _list(await _metadata('list'));
    if (!_loaded) {
      try {
        final preferences = await SharedPreferences.getInstance();
        _savedPluginOrder =
            preferences.getStringList(_pluginOrderPreference) ?? const [];
        _pluginOrder = _savedPluginOrder;
      } catch (_) {
        // Keep the default order if the saved preference cannot be read.
      }
    }
    final next = <String, NovelPlugin>{};
    for (final row in rows) {
      final package = NovelPlugin.fromMetadata(_object(row));
      final previous = _packages[package.id];
      next[package.id] = previous != null && previous.samePackage(package)
          ? previous
          : package;
    }
    for (final id in _packages.keys) {
      if (!identical(_packages[id], next[id])) _sources.remove(id)?.close();
    }
    _packages
      ..clear()
      ..addAll(next);
    _loaded = true;
    notifyListeners();
  }

  ApiClient? mediaApi(String id, {String kind = 'video'}) {
    final capability = kind == 'audio'
        ? NovelCapability.audioProvider
        : NovelCapability.mediaCatalog;
    if (plugin(id)?.capabilities.contains(capability) != true) {
      return null;
    }
    return switch (source(id)) {
      _NativeNovelSource source => source._api,
      _JsonNovelSource source => source._mediaApi,
      _ => null,
    };
  }

  NovelSource source(String id) {
    final package = plugin(id);
    if (package == null) throw const FormatException('请先导入此书源的 ZIP 插件');
    return _sources.putIfAbsent(package.id, () {
      final client = _WasmSourceClient(package, _bridge);
      return package.usesNativeProtocol
          ? _NativeNovelSource(package, client)
          : _JsonNovelSource(package, client);
    });
  }

  Future<bool> signIn(String id, {bool? dark, bool eink = false}) async {
    await load();
    final package = plugin(id);
    final login = package?.login;
    if (package == null || login == null) {
      throw const ApiException('请先导入支持网页登录的书源插件');
    }
    final session = await login.open(
      package.loginProfile,
      package.name,
      dark: dark,
      eink: eink,
    );
    if (!identical(plugin(id), package)) {
      throw const ApiException('书源已更新或卸载，请重新登录');
    }
    if (session == null) return false;
    await _runLoginAction(package, 'complete', {'cookie': session});
    return true;
  }

  Future<void> clearLogin(String id) async {
    await load();
    final package = plugin(id);
    if (package?.login == null) return;
    await _runLoginAction(package!, 'clear', const {});
    await SourceLogin.clear(package.loginProfile);
  }

  Future<void> _runLoginAction(
    NovelPlugin package,
    String operation,
    Map<String, String> body,
  ) async {
    await _post(package, '/v1/auth/$operation', body);
  }

  Future<Map<String, dynamic>> _post(
    NovelPlugin package,
    String path,
    Map<String, Object?> body,
  ) async {
    final bytes = await _bridge('request', {
      'sourceId': package.id,
      'version': package.version,
      'publisher': package.publisher,
      'method': 'POST',
      'path': path,
      'query': '',
    }, Uint8List.fromList(utf8.encode(jsonEncode(body))));
    if (bytes.length < 4 || ByteData.sublistView(bytes).getInt32(0) != 200) {
      throw const ApiException('书源插件未完成此账号操作');
    }
    if (!identical(plugin(package.id), package)) {
      throw const ApiException('书源已更新或卸载，请重新登录');
    }
    return _object(jsonDecode(utf8.decode(bytes.sublist(4))));
  }

  List<NovelPlugin> get accountPlugins => [
    for (final plugin in plugins)
      if (plugin.login != null &&
          plugin.capabilities.contains(NovelCapability.accountImport))
        plugin,
  ];

  Future<LibraryBackup?> readAccountLibrary(
    String id, {
    void Function(int completed, int total)? onShelfMetadataProgress,
  }) async {
    await load();
    final package = accountPlugins
        .where((plugin) => plugin.id == id)
        .firstOrNull;
    if (package == null) throw const ApiException('此书源不支持账号导入');
    if (!await signIn(id)) return null;
    final source = package.hasNativeCatalog ? ShelfIdentity.defaultSource : id;
    final shelf = <String, ShelfRecord>{};
    final history = <String, Map<String, dynamic>>{};
    final now = DateTime.now();
    for (final collection in ['shelf', 'history']) {
      String? cursor;
      final seen = <String>{};
      var finished = false;
      for (var page = 0; page < 200; page++) {
        final data = await _post(package, '/v1/account/records', {
          'collection': collection,
          'use_current_session': true,
          'cursor': ?cursor,
        });
        final items = data['items'];
        if (items is! List || items.length > 10000) {
          throw const FormatException('书源返回的账号记录无效');
        }
        for (final value in items) {
          final row = _object(value);
          final bookId = _id(row['bookId']);
          if (bookId.startsWith('local_')) continue;
          final timestamp = row['time'];
          final time =
              timestamp is int &&
                  timestamp >= 0 &&
                  timestamp <= 8640000000000000
              ? timestamp
              : 0;
          final item = MediaItem(
            id: bookId,
            title: _text(row['title']),
            cover: _mediaUrl(row['coverUrl']),
            author: _text(row['author']),
            kind: 'book',
            badge: '',
            ep: '',
            source: source,
          );
          if (collection == 'shelf') {
            shelf.putIfAbsent(
              bookId,
              () => ShelfRecord(
                item: item,
                addedAt: time == 0
                    ? now
                    : DateTime.fromMillisecondsSinceEpoch(time),
              ),
            );
          } else if (time > (history[bookId]?['time'] as int? ?? -1)) {
            history[bookId] = {
              ...item.toJson(),
              'bookId': bookId,
              'time': time,
              if (source != ShelfIdentity.defaultSource) 'novelPlugin': true,
            };
          }
        }
        if (shelf.length + history.length > 10000) {
          throw const FormatException('账号记录超过导入上限');
        }
        final next = data['nextCursor'];
        if (next == null) {
          finished = true;
          break;
        }
        if (next is! String ||
            next.isEmpty ||
            next.length > 4096 ||
            !seen.add(next)) {
          throw const FormatException('书源返回的账号分页无效');
        }
        cursor = next;
      }
      if (!finished) throw const FormatException('账号记录超过分页上限');
    }
    if (shelf.isEmpty && history.isEmpty) {
      throw const FormatException('书源没有返回可导入的账号记录');
    }
    for (final entry in shelf.entries.toList()) {
      final saved = history[entry.key];
      if (saved == null) continue;
      final record = entry.value;
      final item = record.item;
      final title = _text(saved['title']);
      shelf[entry.key] = ShelfRecord(
        item: item.copyWith(
          title:
              ShelfStore.isMissingTitle(item.title) &&
                  !ShelfStore.isMissingTitle(title)
              ? title
              : null,
          cover: item.cover.isEmpty ? _mediaUrl(saved['cover']) : null,
          author: item.author.trim().isEmpty ? _text(saved['author']) : null,
        ),
        addedAt: record.addedAt,
      );
    }
    final unnamed = shelf.values
        .where((record) => ShelfStore.isMissingTitle(record.item.title))
        .toList();
    if (unnamed.isNotEmpty) {
      final bookSource = this.source(id);
      final remaining = unnamed.iterator;
      var completed = 0;
      onShelfMetadataProgress?.call(completed, unnamed.length);
      Future<void> completeNames() async {
        while (remaining.moveNext()) {
          final record = remaining.current;
          final item = record.item;
          try {
            final detail = await bookSource.book(item.id);
            if (!ShelfStore.isMissingTitle(detail.title)) {
              shelf[item.id] = ShelfRecord(
                item: item.copyWith(
                  title: detail.title,
                  cover: item.cover.isEmpty ? detail.cover : null,
                  author: item.author.trim().isEmpty ? detail.author : null,
                ),
                addedAt: record.addedAt,
              );
            }
          } on Exception {
            // Keep the collection entry when an individual book is unavailable.
          }
          onShelfMetadataProgress?.call(++completed, unnamed.length);
        }
      }

      // Use the selected source's public detail route. Account cookies stay in
      // the account routes and are never passed to metadata requests.
      await Future.wait([completeNames(), completeNames()]);
    }
    return LibraryBackup.capture(
      shelf: shelf.values.toList(),
      history: history.values.toList(),
      watched: {},
    );
  }

  Future<void> cancelLogin(String id) async {
    final package = plugin(id);
    if (package != null) await SourceLogin.cancel(package.loginProfile);
  }

  NovelPlugin? get catalogPlugin {
    final candidates = plugins
        .where((plugin) => plugin.hasNativeCatalog)
        .toList();
    return candidates.length == 1 ? candidates.single : null;
  }

  ApiClient? get catalogApi {
    final plugin = catalogPlugin;
    return plugin == null ? null : source(plugin.id).fullApi;
  }

  Future<NovelBookstorePage> bookstorePage(
    NovelBookstoreChannel channel, {
    int offset = 0,
    String? sessionId,
  }) {
    final plugin = catalogPlugin;
    if (plugin == null) {
      throw const FormatException('请更新书源插件');
    }
    return (source(plugin.id) as _NativeNovelSource).bookstorePage(
      channel,
      offset: offset,
      sessionId: sessionId,
    );
  }

  Future<Map<String, dynamic>> inspectZip(String path) async =>
      _object(await _metadata('inspect', archive: await _readArchive(path)));

  Future<void> installZip(
    String path,
    String fingerprint, {
    String? resetPublisher,
  }) => _enqueue(() async {
    await load();
    await _metadata(
      'install',
      arguments: {
        'fingerprint': fingerprint,
        'resetPublisher': ?resetPublisher,
      },
      archive: await _readArchive(path),
    );
    await _refresh();
  });

  Future<void> uninstall(String id) => _enqueue(() async {
    await load();
    await _metadata('uninstall', arguments: {'sourceId': id});
    await _refresh();
  });

  /// Moves [id] immediately and saves the order in the background once loaded.
  Future<void> reorderPlugin(String id, String targetId) async {
    if (!_loaded) await load();
    final order = installedPlugins.map((package) => package.id).toList();
    final oldIndex = order.indexOf(id);
    final newIndex = order.indexOf(targetId);
    if (oldIndex == -1 || newIndex == -1 || oldIndex == newIndex) return;
    order.insert(newIndex, order.removeAt(oldIndex));

    _pluginOrder = order;
    final save = _enqueue(() async {
      try {
        final preferences = await SharedPreferences.getInstance();
        if (!await preferences.setStringList(_pluginOrderPreference, order)) {
          throw const ApiException('书源排序保存失败，请重试');
        }
        _savedPluginOrder = order;
      } catch (_) {
        if (!identical(_pluginOrder, order)) return;
        _pluginOrder = _savedPluginOrder;
        notifyListeners();
        throw const ApiException('书源排序保存失败，请重试');
      }
    });
    notifyListeners();
    await save;
  }

  Future<Object?> _metadata(
    String action, {
    Map<String, String> arguments = const {},
    Uint8List? archive,
  }) async {
    final bytes = await _bridge(action, arguments, archive ?? Uint8List(0));
    return _object(jsonDecode(utf8.decode(bytes)))['value'];
  }

  static Future<Uint8List> _readArchive(String path) async {
    final buffer = BytesBuilder(copy: false);
    await for (final part in File(path).openRead()) {
      if (buffer.length + part.length > _maximumZipBytes) {
        throw const ApiException('书源 ZIP 超出 16 MiB');
      }
      buffer.add(part);
    }
    return buffer.takeBytes();
  }

  static Future<void>? _storageReady;

  static Future<void> _prepareStorage() async {
    final key = await SecureKeyProvider.instance.devicePoolKey();
    if (key == null) throw const FormatException('书源安全存储不可用');
    await rust.setDevicePoolKey(key: key);
  }

  static Future<Uint8List> _runNative(
    String action,
    Map<String, String> arguments,
    Uint8List archive,
  ) async {
    await RustBackendTransport.ensureRuntime();
    if (action == 'request') {
      final ready = _storageReady ??= _prepareStorage();
      try {
        await ready;
      } catch (_) {
        if (identical(ready, _storageReady)) _storageReady = null;
        rethrow;
      }
    }
    final root = await getApplicationSupportDirectory();
    try {
      return await rust.novelZipOperate(
        supportDir: root.path,
        action: action,
        arguments: jsonEncode(arguments),
        archive: archive,
      );
    } on String catch (message) {
      throw ApiException(message);
    }
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _writes.then((_) => action());
    _writes = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  @override
  void dispose() {
    for (final source in _sources.values) {
      source.close();
    }
    super.dispose();
  }
}

Future<void> ensureNovelAccountImport(String sourceId) async {
  final registry = NovelPluginRegistry.instance;
  await registry.load();
  if (registry.plugin(sourceId)?.login == null ||
      !registry
          .source(sourceId)
          .optional
          .supports(NovelCapability.accountImport)) {
    throw const ApiException('请先导入支持在线账号导入和网页登录的书源插件');
  }
}

class _WasmSourceClient extends http.BaseClient {
  _WasmSourceClient(this.plugin, this._bridge);

  final NovelPlugin plugin;
  final NovelZipBridge _bridge;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method != 'GET' &&
        !((plugin.hasNativeCatalog ||
                plugin.capabilities.contains(NovelCapability.commentReplies)) &&
            request.method == 'POST' &&
            request.url.path.startsWith('/api/v1/comments/') &&
            request.url.path.endsWith('/replies'))) {
      throw UnsupportedError(request.method);
    }
    final bytes = await _bridge('request', {
      'sourceId': plugin.id,
      'version': plugin.version,
      'publisher': plugin.publisher,
      if (request.method != 'GET') 'method': request.method,
      'path': request.url.path,
      'query': request.url.query,
    }, Uint8List(0));
    if (bytes.length < 4) throw const FormatException('书源未返回数据');
    final status = ByteData.sublistView(bytes).getInt32(0);
    return http.StreamedResponse(
      Stream.value(Uint8List.sublistView(bytes, 4)),
      status,
      headers: const {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }
}

// The platform client transports these requests directly to the installed
// provider. This origin is only used to construct request paths.
final _packageOrigin = Uri.https('novel-source.invalid');

class _NativeNovelSource extends NovelSource {
  _NativeNovelSource(this.plugin, http.Client client)
    : _client = _ScopedNovelClient(client);

  final NovelPlugin plugin;
  final _ScopedNovelClient _client;
  late final _api = ApiClient(
    baseUrl: '$_packageOrigin',
    client: _client,
    resourceTransport: BackendService.instance.transport,
  );
  final _active = <BackendRequest>{};
  bool _closed = false;
  String get id => plugin.id;

  @override
  ApiClient? get fullApi => plugin.hasNativeCatalog ? _api : null;

  @override
  late final NovelSourceCapabilities optional = NovelSourceCapabilities._(
    plugin,
    legacy: this,
    json: _JsonNovelSource.withClient(plugin, _client),
  );

  @override
  Future<BookDetail> detail(String bookId) =>
      _request(() => _api.bookDetail(bookId));

  @override
  Future<List<List<Chapter>>> volumes(String bookId) =>
      _request(() => _api.directoryChapters(bookId));

  Future<NovelBookstorePage> bookstorePage(
    NovelBookstoreChannel channel, {
    required int offset,
    required String? sessionId,
  }) => _request(() async {
    final tabType = channel == NovelBookstoreChannel.recommended ? 2 : 25;
    final page = await _api.homepagePage(
      tabType: tabType,
      offset: offset,
      sessionId: sessionId,
    );
    if (page.tabScoped && page.answeredTabType != tabType) {
      throw const FormatException('书源返回了其他栏目');
    }
    final books = <String, MediaItem>{};
    final stream = page.cells
        .where(
          (cell) => const {
            kHomeCellMixedFeedShowType,
            kHomeCellDoubleRowFeedShowType,
          }.contains(cell.showType),
        )
        .expand((cell) => cell.flatten())
        .where((item) => item.kind == 'book')
        .toList();
    for (final item in stream.isEmpty ? page.items : stream) {
      if (item.kind == 'book' && item.id.isNotEmpty) {
        books.putIfAbsent(item.id, () => item.copyWith(source: id));
      }
    }
    final next = page.nextOffset;
    return (
      items: books.values.toList(),
      nextOffset: next != null && next > offset ? next : null,
      sessionId: page.sessionId ?? sessionId,
      cells: page.cells,
    );
  });

  Future<NovelBookstorePage> channelPage(
    String channel, {
    required int offset,
    required String? sessionId,
  }) {
    if (channel == 'recommended' || channel == 'novels') {
      return bookstorePage(
        channel == 'recommended'
            ? NovelBookstoreChannel.recommended
            : NovelBookstoreChannel.novels,
        offset: offset,
        sessionId: sessionId,
      );
    }
    return _request(() async {
      if (channel == 'stories') {
        final page = await _api.ugcStories(
          offset: offset,
          sessionId: sessionId,
        );
        return (
          items: [
            for (final story in page.items)
              if (story.relatedBookId.isNotEmpty)
                MediaItem(
                  id: story.relatedBookId,
                  title: story.title,
                  cover: story.cover,
                  author: story.author,
                  badge: '',
                  ep: '',
                  kind: 'book',
                  intro: story.summary,
                  source: id,
                ),
          ],
          cells: const <HomeCell>[],
          nextOffset: page.hasMore ? page.nextOffset : null,
          sessionId: page.sessionId ?? sessionId,
        );
      }
      if (channel == 'comics' || channel == 'audiobooks') {
        final manga = channel == 'comics';
        final kind = manga ? 'manga' : 'audio';
        final tabs = await _api.searchTabs(
          manga ? '漫画' : '听书',
          tabType: manga ? 8 : 2,
          offset: offset,
          pluginMedia: true,
        );
        final tab = tabs
            .where((tab) => tab.items.any((item) => item.kind == kind))
            .firstOrNull;
        return (
          items: [
            for (final item in tab?.items ?? <MediaItem>[])
              if (item.kind == kind) item.copyWith(source: id),
          ],
          cells: const <HomeCell>[],
          nextOffset: tab?.hasMore == false ? null : tab?.nextOffset,
          sessionId: null,
        );
      }
      final tabType = switch (channel) {
        'dramas' => 8,
        'animated' => 24,
        _ => throw const FormatException('此书源没有该栏目'),
      };
      final kind = channel == 'dramas' ? 'video' : 'manju';
      final page = await _api.homepagePage(
        tabType: tabType,
        offset: offset,
        sessionId: sessionId,
        pluginMedia: true,
      );
      if (page.tabScoped && page.answeredTabType != tabType) {
        throw const FormatException('书源返回了其他栏目');
      }
      return (
        items: [
          for (final item in page.items)
            if (item.kind == kind) item.copyWith(source: id),
        ],
        cells: const <HomeCell>[],
        nextOffset: page.nextOffset,
        sessionId: page.sessionId ?? sessionId,
      );
    });
  }

  Future<T> _request<T>(Future<T> Function() body) async {
    if (_closed) throw StateError('书源已卸载或更新');
    final request = BackendRequest();
    _active.add(request);
    try {
      return await _api.withCancellation(request, body);
    } finally {
      _active.remove(request);
    }
  }

  @override
  Future<NovelSearchPage> search(String query, {String? cursor}) =>
      _request(() async {
        final offset = cursor == null ? 0 : int.parse(cursor);
        final tabs = await _api.searchTabs(query, tabType: 3, offset: offset);
        final tab = tabs
            .where((tab) => tab.title == '小说' || tab.title == '书籍')
            .firstOrNull;
        final next = tab?.nextOffset;
        return (
          items: tab?.items.where((item) => item.kind == 'book').toList() ?? [],
          nextCursor: next != null && next > offset && tab?.hasMore != false
              ? '$next'
              : null,
        );
      });

  @override
  Future<MediaItem> book(String bookId) => _request(() async {
    final detail = await _api.bookDetail(bookId);
    return MediaItem(
      id: bookId,
      title: detail.title,
      cover: detail.cover,
      author: detail.author.name,
      badge: '',
      ep: '',
      kind: 'book',
      intro: detail.abstract,
      categories: detail.tags,
      source: id,
    );
  });

  @override
  Future<List<Chapter>> directory(String bookId) => _request(
    () async => [
      for (final volume in await _api.directoryChapters(bookId)) ...volume,
    ],
  );

  @override
  Future<ChapterContent> chapter(String bookId, Chapter chapter) =>
      _request(() => _api.chapterContent(chapter.itemId));

  @override
  void close() {
    _closed = true;
    for (final request in _active) {
      request.cancel();
    }
    _client.close();
  }
}

/// Releases callers when a source is replaced. In-progress WASM requests
/// can finish in Rust, and their results are discarded here.
class _ScopedNovelClient extends http.BaseClient {
  _ScopedNovelClient(this._client);

  final http.Client _client;
  final _inFlight = <Completer<http.StreamedResponse>>{};
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (_closed) throw StateError('书源已卸载或更新，请重新打开');
    final reply = Completer<http.StreamedResponse>();
    _inFlight.add(reply);
    unawaited(
      Future.sync(() => _client.send(request)).then(
        (response) {
          if (_inFlight.remove(reply)) reply.complete(response);
        },
        onError: (Object error, StackTrace stack) {
          if (_inFlight.remove(reply)) reply.completeError(error, stack);
        },
      ),
    );
    return reply.future;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    for (final reply in _inFlight) {
      reply.completeError(StateError('书源已卸载或更新，请重新打开'));
    }
    _inFlight.clear();
    _client.close();
  }
}

class _JsonNovelSource extends NovelSource {
  _JsonNovelSource(this.plugin, http.Client client)
    : _client = _ScopedNovelClient(client);

  _JsonNovelSource.withClient(this.plugin, this._client);

  @override
  late final NovelSourceCapabilities optional = NovelSourceCapabilities._(
    plugin,
    json: this,
  );

  final NovelPlugin plugin;
  final _ScopedNovelClient _client;
  late final _mediaApi = ApiClient(
    baseUrl: '$_packageOrigin',
    client: _client,
    resourceTransport: BackendService.instance.transport,
  );
  static const _timeout = Duration(seconds: 20);

  Future<Map<String, dynamic>> _get(
    List<String> path, [
    Map<String, String>? query,
  ]) async {
    final base = _packageOrigin;
    final uri = base.replace(
      pathSegments: [
        ...base.pathSegments.where((segment) => segment.isNotEmpty),
        'v1',
        ...path,
      ],
      queryParameters: query,
    );
    final abort = Completer<void>();
    try {
      return await (() async {
        final request = http.AbortableRequest(
          'GET',
          uri,
          abortTrigger: abort.future,
        )..headers['accept'] = 'application/json';
        final response = await _client.send(request);
        if (response.statusCode != 200) {
          throw FormatException('书源请求失败（HTTP ${response.statusCode}）');
        }
        final bytes = await response.stream.toBytes();
        return _object(jsonDecode(utf8.decode(bytes)));
      })().timeout(_timeout);
    } finally {
      abort.complete();
    }
  }

  MediaItem _item(Map<String, dynamic> json) => MediaItem(
    id: _id(json['bookId']),
    title: _requiredText(json['title']),
    cover: _mediaUrl(json['coverUrl']),
    author: _text(json['author']),
    badge: _text(json['badge']),
    ep: '',
    kind: 'book',
    readCount: _countText(json['readCount']),
    intro: _text(json['intro']),
    score: _itemScore(json['score']),
    categories: _stringList(json['tags']),
    creationStatus: json['creationStatus'] is int
        ? json['creationStatus'] as int
        : -1,
    wordNumber: json['wordNumber'] is int ? json['wordNumber'] as int : 0,
    source: plugin.id,
  );

  @override
  Future<NovelSearchPage> search(String query, {String? cursor}) async {
    return _searchWithFilters(query, cursor: cursor, filters: const {});
  }

  Future<NovelSearchPage> _searchWithFilters(
    String query, {
    String? cursor,
    required Map<String, String> filters,
  }) async {
    final page = await _get(
      ['search'],
      {
        'q': query,
        'cursor': ?cursor,
        if (filters.isNotEmpty) 'filters': jsonEncode(filters),
      },
    );
    return (
      items: [for (final item in _list(page['items'])) _item(_object(item))],
      nextCursor: _cursor(page['nextCursor']),
    );
  }

  @override
  Future<MediaItem> book(String bookId) async {
    final item = _item(await _get(['books', _id(bookId)]));
    if (item.id != bookId) throw const FormatException('书源返回了其他书籍');
    return item;
  }

  @override
  Future<BookDetail> detail(String bookId) async {
    final payload = await _get(['books', _id(bookId)]);
    final item = _item(payload);
    if (item.id != bookId) throw const FormatException('书源返回了其他书籍');
    return BookDetail(
      bookId: bookId,
      title: item.title,
      author: BookAuthor(name: item.author, id: _text(payload['authorId'])),
      abstract: item.intro,
      cover: item.cover,
      tags: item.categories,
      creationStatus: item.creationStatus,
      wordNumber: item.wordNumber,
      source: item.source,
    );
  }

  @override
  Future<List<Chapter>> directory(String bookId) async {
    final result = <Chapter>[];
    final ids = <String>{};
    final cursors = <String>{};
    String? cursor;
    do {
      final page = await _get(
        ['books', _id(bookId), 'chapters'],
        {'cursor': ?cursor},
      );
      for (final entry in _list(page['items'])) {
        final item = _object(entry);
        final id = _id(item['chapterId']);
        if (ids.add(id)) {
          result.add(
            Chapter(
              itemId: id,
              title: _requiredText(item['title']),
              volumeName: _text(item['volumeName']),
              version: _text(item['version']),
            ),
          );
        }
      }
      cursor = _cursor(page['nextCursor']);
      if (result.length > 50000 ||
          (cursor != null && (cursors.length >= 200 || !cursors.add(cursor)))) {
        throw const FormatException('书源目录分页异常或超出限制');
      }
    } while (cursor != null);
    return result;
  }

  @override
  Future<ChapterContent> chapter(String bookId, Chapter chapter) async {
    final response = await _get([
      'books',
      _id(bookId),
      'chapters',
      _id(chapter.itemId),
    ]);
    final blocks = <ChapterBlock>[];
    final sourceParagraphIds = optional.supports(
      NovelCapability.sourceParagraphIds,
    );
    var paragraphOrdinal = 0;
    for (final raw in _list(response['blocks'])) {
      final block = _object(raw);
      switch (block['type']) {
        case 'paragraph':
          blocks.add(
            ChapterParagraph(
              _requiredText(block['text']),
              paraIndex: switch (block['paraIndex']) {
                final int index when index >= 0 => index,
                _ => null,
              },
              legacyParaIndex: sourceParagraphIds ? paragraphOrdinal++ : null,
            ),
          );
        case 'image':
          final url = _mediaUrl(block['url']);
          if (url.isNotEmpty) {
            blocks.add(ChapterImage(url: url, alt: _text(block['alt'])));
          }
        default:
          throw const FormatException('未知的正文区块');
      }
    }
    if (blocks.isEmpty) throw const FormatException('书源未返回正文');
    return ChapterContent(
      blocks: blocks,
      illustrationsChecked: response['illustrationsChecked'] != false,
      sourceParagraphIds: sourceParagraphIds,
    );
  }

  @override
  void close() => _client.close();
}

Map<String, dynamic> _object(Object? value) {
  if (value is Map<String, dynamic>) return value;
  throw const FormatException('书源数据格式无效');
}

List<dynamic> _list(Object? value) {
  if (value is List) return value;
  throw const FormatException('书源列表格式无效');
}

String _countText(Object? value) => switch (value) {
  final int count when count > 0 => count.toString(),
  final String count => count,
  _ => '',
};

double? _itemScore(Object? value) {
  final score = switch (value) {
    final num number => number.toDouble(),
    final String text => double.tryParse(text.trim()),
    _ => null,
  };
  return score != null && score > 0 && score <= 10 ? score : null;
}

List<String> _stringList(Object? value) => value is List
    ? value.whereType<String>().toList(growable: false)
    : const [];

String _text(Object? value) => value is String ? value : '';

String _requiredText(Object? value) {
  final text = _text(value);
  if (text.trim().isEmpty) throw const FormatException('书源缺少必填文本');
  return text;
}

String? _cursor(Object? value) {
  if (value == null) return null;
  if (value is String && value.isNotEmpty && value.length <= 1024) return value;
  throw const FormatException('书源分页游标无效');
}

String _id(Object? value) {
  if (value is String && ShelfIdentity.isValidContentId(value)) return value;
  throw const FormatException('书籍或章节标识无效');
}

String _mediaUrl(Object? value) {
  final url = value is String ? Uri.tryParse(value) : null;
  return url != null &&
          url.scheme == 'https' &&
          url.host.isNotEmpty &&
          url.userInfo.isEmpty
      ? '$url'
      : '';
}
