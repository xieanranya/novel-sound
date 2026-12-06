import 'dart:async';
import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/home_cell.dart';
import '../models/media_item.dart';
import '../services/app_log.dart';
import '../services/app_style_tokens.dart';
import '../services/book_open_preferences.dart';
import '../services/home_continue_preferences.dart';
import '../services/home_daily_quote.dart';
import '../services/home_feed_cache.dart';
import '../services/library_store.dart';
import '../services/novel_plugins.dart';
import '../services/search_filters.dart';
import '../services/user_facing_error.dart';
import '../widgets/home/classic_home_skeleton.dart';
import '../widgets/home/home_archive.dart' show homeCardTitleSize;
import '../widgets/home/home_cell_blocks.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_hero.dart';
import '../widgets/home/novel_source_selector.dart';
import '../widgets/home/home_masthead.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_reading_row.dart';
import '../widgets/home/home_sheet.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/home/home_skeleton.dart';
import '../widgets/home/home_tab_bar.dart';
import '../widgets/home/ugc_story_feed.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/tab_swipe_area.dart';
import '../widgets/home/home_theme_toggle.dart';
import '../widgets/home/novel_home_filter_bar.dart';
import '../widgets/reorderable_row.dart';
import '../widgets/wenku/book_collection_layout.dart';
import 'detail_page.dart';
import 'novel_plugins_page.dart';
import 'rank_page.dart';
import 'search_page.dart';
import 'ugc_story_provider.dart';

class PluginHomePage extends StatefulWidget {
  const PluginHomePage({super.key, this.registry, this.scrollController});

  final NovelPluginRegistry? registry;
  final ScrollController? scrollController;

  @override
  State<PluginHomePage> createState() => _PluginHomePageState();
}

class _PluginHomePageState extends State<PluginHomePage> {
  static const _channelPreference = 'home.novelChannels.';
  late final _registry = widget.registry ?? NovelPluginRegistry.instance;
  final _feeds = <(NovelPlugin, String), _ChannelFeed>{};
  final _rankPreviews = <NovelPlugin, _RankPreview>{};
  final _readyStoryFeeds = <NovelPlugin>{};
  final _lastChannels = <String, String>{};
  final _scrolls = PageStorageBucket();
  final _channelScrolls = <(String, String), ScrollController>{};
  final _tabProgress = ValueNotifier<double>(0);
  ScrollController? _externalScroll;
  ScrollPosition? _externalPosition;
  SharedPreferences? _preferences;
  NovelPlugin? _plugin;
  String? _channel;
  String? _error;
  bool _ready = false;
  Listenable? _history;

  NovelSourceCapabilities? get _capabilities {
    final plugin = _plugin;
    return plugin == null ? null : _registry.source(plugin.id).optional;
  }

  @override
  void initState() {
    super.initState();
    _registry.addListener(_packagesChanged);
    final library = LibraryStore.instance;
    if (library.isInitialized) {
      _history = library.historyListenable..addListener(_historyChanged);
    }
    HomeContinuePreferences.instance.dismissedId.addListener(_historyChanged);
    unawaited(HomeContinuePreferences.instance.load());
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      _preferences = preferences;
      HomeDailyQuote.instance.preload(preferences);
      await _registry.loadHomeSourcePreference();
      await _registry.load();
    } catch (error) {
      _error = userFacingError(error);
    }
    if (!mounted) return;
    _ready = true;
    _packagesChanged();
  }

  void _historyChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _registry.removeListener(_packagesChanged);
    _history?.removeListener(_historyChanged);
    if (_externalPosition case final position?) {
      _externalScroll?.detach(position);
    }
    for (final controller in _channelScrolls.values) {
      controller.dispose();
    }
    _tabProgress.dispose();
    HomeContinuePreferences.instance.dismissedId.removeListener(
      _historyChanged,
    );
    super.dispose();
  }

  void _packagesChanged() {
    if (!_ready || !mounted) return;
    _feeds.removeWhere(
      (key, _) => !identical(_registry.plugin(key.$1.id), key.$1),
    );
    bool wasReplaced(NovelPlugin plugin) =>
        !identical(_registry.plugin(plugin.id), plugin);
    _rankPreviews.removeWhere((plugin, _) => wasReplaced(plugin));
    _readyStoryFeeds.removeWhere(wasReplaced);
    _selectSource(_registry.homeSource);
  }

  void _selectSource(NovelPlugin? plugin) {
    _tabProgress.value = 0;
    if (_plugin != plugin) {
      if (_plugin case final previous?) {
        if (_channel case final previousChannel?) {
          _lastChannels[previous.id] = previousChannel;
          final feed = _feeds[(previous, previousChannel)];
          if (feed != null && feed.loading) {
            feed.generation++;
            feed.loading = false;
          }
        }
      }
    }
    setState(() {
      _plugin = plugin;
      final channels = _visibleChannels();
      final previousChannel = plugin == null ? null : _lastChannels[plugin.id];
      _channel = channels.any((entry) => entry.id == previousChannel)
          ? previousChannel
          : channels.firstOrNull?.id;
      if (plugin != null && _channel != null) {
        _lastChannels[plugin.id] = _channel!;
      }
    });
    _ensureFeed();
  }

  List<({NovelHomeChannel channel, bool visible})> _configuredChannels() {
    final sourceId = _plugin?.id;
    final available = _capabilities?.channels ?? const [];
    final remaining = {for (final channel in available) channel.id: channel};
    final result = <({NovelHomeChannel channel, bool visible})>[];
    final stored = sourceId == null
        ? null
        : _preferences?.getString('$_channelPreference$sourceId');
    if (stored != null) {
      try {
        final entries = jsonDecode(stored) as List;
        for (final entry in entries) {
          if (entry is! List || entry.length != 2) continue;
          final channel = remaining.remove(entry.first);
          if (channel != null) {
            result.add((channel: channel, visible: entry.last != false));
          }
        }
      } on FormatException {
        // Ignore old or damaged preferences.
      } on TypeError {
        // Ignore values saved in an incompatible format.
      }
    }
    result.addAll(
      remaining.values.map((item) => (channel: item, visible: true)),
    );
    return result;
  }

  List<NovelHomeChannel> _visibleChannels() {
    final available = _capabilities?.channels ?? const [];
    if (available.length <= 1) return available;
    return [
      for (final item in _configuredChannels())
        if (item.visible) item.channel,
    ];
  }

  void _selectChannel(String id) {
    if (_channel == id) return;
    setState(() {
      _channel = id;
      _lastChannels[_plugin!.id] = id;
    });
    _ensureFeed();
  }

  void _ensureFeed() {
    final plugin = _plugin;
    final channel = _channel;
    final capabilities = _capabilities;
    if (plugin == null || channel == null || capabilities == null) return;
    if (channel == 'stories' && capabilities.storyFeedApi != null) {
      if (_readyStoryFeeds.contains(plugin)) {
        unawaited(_ensureRankPreview(plugin, channel, capabilities));
      }
      return;
    }
    final feed = _feedFor(plugin, channel);
    if (feed.loading) return;
    if (feed.loaded) {
      unawaited(_ensureRankPreview(plugin, channel, capabilities));
    } else {
      unawaited(_load());
    }
  }

  bool _showsRank(String channel, NovelSourceCapabilities capabilities) =>
      capabilities.supports(NovelCapability.rankings) &&
      channel == _visibleChannels().firstOrNull?.id;

  Iterable<HomeCell> _rankCells(_ChannelFeed? feed) =>
      (feed?.cells ?? const <HomeCell>[]).where(
        (cell) => cell.showType == kHomeCellRankShowType && !cell.isEmpty,
      );

  Future<void> _ensureRankPreview(
    NovelPlugin plugin,
    String channel,
    NovelSourceCapabilities capabilities, {
    bool refresh = false,
  }) async {
    if (!identical(_plugin, plugin) ||
        _channel != channel ||
        !_showsRank(channel, capabilities) ||
        _rankCells(_feeds[(plugin, channel)]).isNotEmpty) {
      return;
    }
    final previous = _rankPreviews[plugin];
    if (previous != null && (previous.loading || !refresh)) return;
    final preview = _rankPreviews[plugin] = previous ?? _RankPreview();
    preview.loading = true;
    final cell = await _loadRankPreviewCell(capabilities, plugin.id);
    if (!mounted || !identical(_rankPreviews[plugin], preview)) return;
    setState(() {
      preview.loading = false;
      if (cell != null) preview.cell = cell;
    });
  }

  _ChannelFeed _feedFor(NovelPlugin plugin, String channel) =>
      _feeds.putIfAbsent((plugin, channel), () {
        final feed = _ChannelFeed();
        final cached = HomeFeedCache.instance.loadPlugin(
          plugin.id,
          plugin.publisher,
          channel,
          pluginVersion: plugin.version,
        );
        if (cached != null) {
          feed.cells = cached.cells;
          feed.filters = cached.filters;
          feed.results.addAll(cached.items);
        }
        return feed;
      });

  Future<void> _load({bool more = false, bool refresh = false}) async {
    final plugin = _plugin;
    final channel = _channel;
    final capabilities = _capabilities;
    if (plugin == null || channel == null || capabilities == null) return;
    final feed = _feedFor(plugin, channel);
    if ((!refresh && feed.loading) || (more && feed.cursor == null)) return;
    final generation = ++feed.generation;
    final remoteFilters = remoteNovelFilterSelections(
      feed.filters,
      feed.selections,
    );
    final unfilteredFirstPage = !more && remoteFilters.isEmpty;
    setState(() {
      feed.loading = true;
      feed.error = null;
    });
    try {
      final page = await capabilities.home(
        channel,
        cursor: more ? feed.cursor : null,
        filters: remoteFilters,
      );
      if (!mounted || !_current(plugin, channel, feed, generation)) return;
      setState(() {
        if (!more) {
          feed.results.clear();
          feed.cursors.clear();
          feed.cells = [
            if (!unfilteredFirstPage &&
                !page.cells.any(
                  (cell) => cell.showType == kHomeCellRankShowType,
                ))
              ..._rankCells(feed),
            ...page.cells,
          ];
        }
        // Later pages or filtered results can omit the selector.
        final nextFilters = page.filters ?? const <NovelSearchFilter>[];
        if (unfilteredFirstPage || nextFilters.isNotEmpty) {
          feed.filters = nextFilters;
          reconcileNovelFilterSelections(nextFilters, feed.selections);
        }
        feed.updateResultFilters();
        feed.results.addAll(page.items);
        final cursor = page.nextCursor;
        feed.cursor = cursor != null && feed.cursors.add(cursor)
            ? cursor
            : null;
        feed.loaded = true;
      });
      if (unfilteredFirstPage) {
        unawaited(
          HomeFeedCache.instance.savePlugin(
            plugin.id,
            plugin.publisher,
            channel,
            feed.results.items.toList(),
            cells: feed.cells,
            pluginVersion: plugin.version,
            filters: feed.filters,
          ),
        );
      }
    } catch (error) {
      if (!mounted || !_current(plugin, channel, feed, generation)) return;
      setState(() {
        feed.error = userFacingError(
          error,
        ).replaceFirst(RegExp(r'后重试$|，请(?:稍后)?重试$'), '');
        feed.retryMore = more;
      });
    } finally {
      if (mounted && _current(plugin, channel, feed, generation)) {
        setState(() => feed.loading = false);
        if (!more) {
          unawaited(
            _ensureRankPreview(
              plugin,
              channel,
              capabilities,
              refresh: refresh && unfilteredFirstPage,
            ),
          );
        }
      }
    }
  }

  bool _current(
    NovelPlugin plugin,
    String channel,
    _ChannelFeed feed,
    int generation,
  ) =>
      identical(_feeds[(plugin, channel)], feed) &&
      feed.generation == generation;

  Future<HomeCell?> _loadRankPreviewCell(
    NovelSourceCapabilities capabilities,
    String sourceId,
  ) async {
    const logTag = 'home-rank';
    var stage = '读取榜单目录';
    try {
      final catalog = await capabilities.rankCatalog();
      if (catalog.rankId.isEmpty || catalog.tabs.isEmpty) {
        AppLog.w(logTag, '书源 $sourceId 的榜单目录缺少榜单 ID 或标签');
        return null;
      }
      final firstTab = catalog.tabs.first;
      final defaultCategoryId = catalog.categories.firstOrNull?.id ?? 0;
      final categoryId = firstTab.isDrama ? 0 : defaultCategoryId;
      stage = '读取首榜书籍（榜单 ${firstTab.algo}，分类 $categoryId）';
      final board = await capabilities.rankBoard(
        rankId: catalog.rankId,
        algo: firstTab.algo,
        categoryId: categoryId,
      );
      final items = [
        for (final entry in board.entries)
          if (entry.id.isNotEmpty)
            entry.toMediaItem().copyWith(source: sourceId),
      ];
      if (items.isEmpty) {
        AppLog.w(logTag, '书源 $sourceId 的首榜没有有效书籍（分类 $categoryId）');
        return null;
      }
      return HomeCell.rankPreview(
        catalog: catalog,
        algo: firstTab.algo,
        categoryId: defaultCategoryId,
        items: items,
      );
    } catch (error) {
      AppLog.w(logTag, '书源 $sourceId $stage 失败', error: error);
      return null;
    }
  }

  Widget _sourceButton(HomePalette palette) => NovelSourceSelector(
    triggerKey: const Key('home_plugin_source'),
    registry: _registry,
    plugin: _plugin,
    palette: palette,
    tooltip: '切换首页书源',
    onSelected: _registry.selectHomeSource,
    onImport: () => openNovelPlugins(context, registry: _registry),
  );

  Future<void> _configureChannels() async {
    final plugin = _plugin;
    if (plugin == null || (_capabilities?.channels.length ?? 0) <= 1) return;
    final defaults = _capabilities!.channels;
    final entries = _configuredChannels();
    final result =
        await showHomeSheet<List<({NovelHomeChannel channel, bool visible})>>(
          context: context,
          title: '管理栏目',
          children: [
            StatefulBuilder(
              builder: (context, update) => Column(
                children: [
                  ReorderableListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    proxyDecorator: (child, _, _) => ReorderableRowProxy(
                      backgroundColor: homeSheetColor(HomePalette.of(context)),
                      child: child,
                    ),
                    itemCount: entries.length,
                    onReorderItem: (oldIndex, newIndex) => update(() {
                      entries.insert(newIndex, entries.removeAt(oldIndex));
                    }),
                    itemBuilder: (context, index) {
                      final item = entries[index];
                      return ListTile(
                        key: ValueKey(item.channel.id),
                        leading: ReorderableRowHandle(
                          index: index,
                          icon: LucideIcons.grip_vertical,
                        ),
                        title: Text(item.channel.title),
                        trailing: SettingsSwitch(
                          value: item.visible,
                          onChanged: (value) => update(() {
                            entries[index] = (
                              channel: item.channel,
                              visible: value,
                            );
                          }),
                        ),
                      );
                    },
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => update(() {
                          entries
                            ..clear()
                            ..addAll(
                              defaults.map(
                                (channel) => (channel: channel, visible: true),
                              ),
                            );
                        }),
                        child: const Text('恢复默认'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(context, entries),
                        child: const Text('完成'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
    if (result == null || !mounted || !identical(plugin, _plugin)) return;
    await _preferences?.setString(
      '$_channelPreference${plugin.id}',
      jsonEncode([
        for (final entry in result) [entry.channel.id, entry.visible],
      ]),
    );
    if (mounted && identical(plugin, _plugin)) _selectSource(plugin);
  }

  void _open(MediaItem item) =>
      unawaited(openBookDetail(context, item, novelRegistry: _registry));

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final tokens = AppStyleTokens.of(context);
    final classic = tokens.isClassic;
    final capabilities = _capabilities;
    final visible = _visibleChannels();
    final plugin = _plugin;
    void search() {
      if (plugin == null) {
        openNovelPlugins(context, registry: _registry);
        return;
      }
      final selected = visible
          .where((entry) => entry.id == _channel)
          .firstOrNull;
      final category = switch (selected?.kind) {
        'video' => SearchCategory.video,
        'manju' => SearchCategory.manju,
        'manga' => SearchCategory.manga,
        'audio' => SearchCategory.audio,
        _ => SearchCategory.general,
      };
      Navigator.of(context).push(
        SearchRoute.open<void>(
          context,
          builder: (_) => SearchPage(
            initialCategory: category,
            novelSourceId: plugin.id,
            novelRegistry: _registry,
          ),
        ),
      );
    }

    final categories = [for (final item in visible) HomeCategory(item.title)];
    final selectedIndex = visible.indexWhere((item) => item.id == _channel);
    void select(int index) {
      if (identical(plugin, _plugin)) _selectChannel(visible[index].id);
    }

    if (widget.scrollController != null || _externalPosition != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _syncExternalScroll(),
      );
    }
    return Scaffold(
      backgroundColor: palette.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (classic)
              HomeHero(
                key: ObjectKey(plugin),
                leading: _sourceButton(palette),
                onSearch: search,
                trailing: const HomeThemeToggle(
                  style: HomeThemeToggleStyle.pill,
                ),
                cueLoader:
                    capabilities?.supports(NovelCapability.searchCue) == true
                    ? capabilities!.searchCue
                    : null,
              )
            else
              HomeMasthead(
                leading: _sourceButton(palette),
                onSearch: search,
                trailing: const HomeThemeToggle(),
              ),
            if ((capabilities?.channels.length ?? 0) > 1)
              Row(
                children: [
                  if (visible.isEmpty)
                    const Spacer()
                  else
                    Expanded(
                      child: ValueListenableBuilder<double>(
                        valueListenable: _tabProgress,
                        builder: (_, progress, _) => HomeTabBar(
                          categories: categories,
                          selectedIndex: selectedIndex,
                          onSelect: select,
                          progress: progress,
                        ),
                      ),
                    ),
                  IconButton(
                    key: const Key('home_manage_channels'),
                    tooltip: '管理栏目',
                    onPressed: _configureChannels,
                    icon: const Icon(LucideIcons.sliders_horizontal, size: 19),
                  ),
                ],
              ),
            Expanded(
              child: !_ready
                  ? _feedSkeleton(classic)
                  : plugin == null || capabilities == null || selectedIndex < 0
                  ? Center(
                      child: Text(
                        _error ??
                            (plugin == null
                                ? '导入插件后浏览首页'
                                : capabilities?.channels.isEmpty != false
                                ? '此书源支持搜索'
                                : '已隐藏全部栏目'),
                      ),
                    )
                  : PageStorage(
                      bucket: _scrolls,
                      child: TabSwipeArea.pages(
                        key: ValueKey((
                          plugin,
                          jsonEncode([for (final item in visible) item.id]),
                        )),
                        index: selectedIndex,
                        count: visible.length,
                        onSelect: select,
                        onProgress: (value) => _tabProgress.value = value,
                        pageBuilder: (context, index) => _buildChannel(
                          context,
                          plugin,
                          capabilities,
                          visible[index].id,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // The shell uses this controller to scroll the selected home column to top.
  void _syncExternalScroll() {
    if (!mounted) return;
    final external = widget.scrollController;
    final scroll = _channelScrolls[(_plugin?.id, _channel)];
    final position = external != null && scroll?.hasClients == true
        ? scroll!.position
        : null;
    if (identical(_externalScroll, external) &&
        identical(_externalPosition, position)) {
      return;
    }
    if (_externalPosition case final previous?) {
      _externalScroll?.detach(previous);
    }
    _externalScroll = external;
    _externalPosition = position;
    if (position != null) external!.attach(position);
  }

  Widget _feedSkeleton(bool classic) => SingleChildScrollView(
    child: classic ? const ClassicHomeSkeleton() : const HomeSkeleton(),
  );

  Widget _buildChannel(
    BuildContext context,
    NovelPlugin plugin,
    NovelSourceCapabilities capabilities,
    String channel,
  ) {
    final tokens = AppStyleTokens.of(context);
    final classic = tokens.isClassic;
    final active = identical(plugin, _plugin) && channel == _channel;
    final storyApi = channel == 'stories' ? capabilities.storyFeedApi : null;
    final feed = _feeds[(plugin, channel)];
    final rankSlivers = _showsRank(channel, capabilities)
        ? _buildRankSlivers(plugin, capabilities, feed)
        : const <Widget>[];
    final scroll = _channelScrolls.putIfAbsent((
      plugin.id,
      channel,
    ), ScrollController.new);
    if (storyApi != null) {
      return ProviderScope(
        key: ObjectKey(plugin),
        overrides: [
          ugcStoriesProvider.overrideWith(
            () => UgcStoriesNotifier(api: storyApi),
          ),
        ],
        child: UgcStoryFeed(
          active: active,
          scrollController: scroll,
          api: storyApi,
          leadingSlivers: rankSlivers,
          onInitialLoadComplete: () {
            _readyStoryFeeds.add(plugin);
            unawaited(_ensureRankPreview(plugin, channel, capabilities));
          },
        ),
      );
    }

    if (feed == null ||
        (feed.filters.isEmpty &&
            feed.loading &&
            !feed.loaded &&
            feed.results.items.isEmpty)) {
      return _feedSkeleton(classic);
    }

    final recommended = channel == 'recommended';
    final visibleItems = feed.results.visibleItems;
    final now = recommended ? latestReadingNow(sourceId: plugin.id) : null;

    Future<void> load({bool more = false, bool refresh = false}) async {
      if (identical(plugin, _plugin) && channel == _channel) {
        await _load(more: more, refresh: refresh);
      }
    }

    void reloadCurrent() {
      if (!identical(plugin, _plugin) || channel != _channel) return;
      feed.results.clear();
      feed.cursors.clear();
      feed.cursor = null;
      feed.loaded = false;
      feed.loading = false;
      unawaited(load(refresh: true));
    }

    void selectFilter(NovelSearchFilter filter, String value) {
      if (!identical(plugin, _plugin) || channel != _channel) return;
      // The panel may have opened from cache before the feed refreshed.
      final current = feed.filters
          .where((candidate) => candidate.id == filter.id)
          .firstOrNull;
      if (current == null ||
          (value.isNotEmpty &&
              !current.options.any((option) => option.id == value))) {
        return;
      }
      if ((feed.selections[filter.id] ?? '') == value) return;
      setState(() {
        if (value.isEmpty) {
          feed.selections.remove(filter.id);
        } else {
          feed.selections[filter.id] = value;
        }
        if (current.field != null) feed.updateResultFilters();
      });
      if (current.field == null) reloadCurrent();
    }

    void clearFilters() {
      if (!identical(plugin, _plugin) || channel != _channel) return;
      if (feed.selections.isEmpty) return;
      final reload = remoteNovelFilterSelections(
        feed.filters,
        feed.selections,
      ).isNotEmpty;
      setState(() {
        feed.selections.clear();
        if (!reload) feed.updateResultFilters();
      });
      if (reload) reloadCurrent();
    }

    return RefreshIndicator(
      onRefresh: () => load(refresh: true),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical &&
              notification.metrics.extentAfter < 480 &&
              feed.error == null &&
              feed.cursor != null) {
            unawaited(load(more: true));
          }
          return false;
        },
        child: CustomScrollView(
          key: PageStorageKey((plugin.id, channel)),
          controller: scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (now != null &&
                !HomeContinuePreferences.instance.isDismissed(now.item))
              SliverToBoxAdapter(
                child: HomeContinueRow(
                  now: now,
                  onOpen: () => unawaited(
                    openBookDetail(
                      context,
                      now.item,
                      entry: BookOpenEntry.shelf,
                    ),
                  ),
                  onDismiss: () =>
                      HomeContinuePreferences.instance.dismiss(now.item),
                ),
              ),
            ...rankSlivers,
            if (feed.filters.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    homeGutter,
                    8,
                    homeGutter,
                    4,
                  ),
                  child: NovelHomeFilterBar(
                    filters: feed.filters,
                    selections: feed.selections,
                    onSelect: selectFilter,
                    onClear: clearFilters,
                  ),
                ),
              ),
            if (visibleItems.isNotEmpty && recommended)
              const SliverToBoxAdapter(child: HomeSectionHeader(title: '为你推荐')),
            if (visibleItems.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  homeGutter,
                  12,
                  homeGutter,
                  0,
                ),
                sliver: BookCollectionSliver(
                  grid: true,
                  masonry: true,
                  masonryLayoutKey: (
                    classic,
                    feed,
                    feed.results.layoutRevision,
                  ),
                  gridDensity: const BookGridDensity.sized(BookGridSize.medium),
                  itemCount: visibleItems.length,
                  itemBuilder: (_, index) {
                    final item = visibleItems[index];
                    return HomeMediaCard(
                      item: item,
                      richDetails: true,
                      radius: classic ? 12 : tokens.coverRadius,
                      titleSize: classic ? 15 : homeCardTitleSize,
                      onTap: () => _open(item),
                    );
                  },
                ),
              )
            else if (feed.loading && feed.results.items.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (feed.error == null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: feed.selections.isNotEmpty
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('暂无符合筛选条件的作品'),
                            TextButton(
                              onPressed: clearFilters,
                              child: const Text('清除筛选'),
                            ),
                          ],
                        )
                      : const Text('暂无内容'),
                ),
              ),
            if (feed.error case final error?)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: homeGutter),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(error),
                      TextButton(
                        onPressed: () => load(more: feed.retryMore),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              ),
            if (feed.cursor != null && !feed.loading && feed.error == null)
              SliverToBoxAdapter(
                child: Center(
                  child: TextButton(
                    onPressed: () => load(more: true),
                    child: const Text('加载更多'),
                  ),
                ),
              ),
            if (feed.loading && feed.loaded)
              const SliverToBoxAdapter(
                child: Center(child: CircularProgressIndicator()),
              ),
            SliverToBoxAdapter(
              child: SizedBox(height: homeBottomClearance(context)),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildRankSlivers(
    NovelPlugin plugin,
    NovelSourceCapabilities capabilities,
    _ChannelFeed? feed,
  ) {
    void openRanks() => Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => RankPage(
          catalogLoader: capabilities.rankCatalog,
          pageLoader: capabilities.rankBoard,
          sourceId: plugin.id,
        ),
      ),
    );

    final cells = _rankCells(feed).toList();
    final fallback = _rankPreviews[plugin]?.cell;
    if (cells.isEmpty && fallback != null) cells.add(fallback);
    return [
      _RankSliver(
        child: cells.isEmpty
            ? ListTile(
                title: const Text('排行榜'),
                trailing: const Icon(LucideIcons.chevron_right),
                onTap: openRanks,
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final cell in cells)
                    HomeRankCell(
                      key: ObjectKey(cell),
                      cell: cell,
                      onOpen: (item) => _open(item.copyWith(source: plugin.id)),
                      onMore: openRanks,
                      loadBoard: (id, algo) async {
                        final rankData = cell.extra['rank_with_category_data'];
                        final defaultCategoryId = rankData is Map
                            ? rankData['default_category_id']
                            : null;
                        final dramaAlgos = rankData is Map
                            ? rankData['drama_algos']
                            : null;
                        final categoryId = defaultCategoryId is int
                            ? defaultCategoryId
                            : 0;
                        final board = await capabilities.rankBoard(
                          rankId: id,
                          algo: algo,
                          categoryId:
                              dramaAlgos is List && dramaAlgos.contains(algo)
                              ? 0
                              : categoryId,
                        );
                        return [
                          for (final entry in board.entries)
                            if (entry.id.isNotEmpty)
                              entry.toMediaItem().copyWith(source: plugin.id),
                        ];
                      },
                    ),
                ],
              ),
      ),
    ];
  }
}

class _RankPreview {
  HomeCell? cell;
  bool loading = false;
}

class _RankSliver extends SliverToBoxAdapter {
  const _RankSliver({required super.child});

  @override
  RenderSliverToBoxAdapter createRenderObject(BuildContext context) =>
      _RenderRankSliver();
}

class _RenderRankSliver extends RenderSliverToBoxAdapter {
  double? _extent;

  @override
  void performLayout() {
    super.performLayout();
    final previous = _extent;
    final extent = _extent = geometry!.scrollExtent;
    // A late preview may replace the compact link above the visible books.
    // Correct the viewport by the height change once that link is offscreen.
    if (previous != null &&
        previous != extent &&
        constraints.scrollOffset >= previous) {
      geometry = SliverGeometry(scrollOffsetCorrection: extent - previous);
    }
  }
}

class _ChannelFeed {
  final results = FilteredMediaResults();
  final cursors = <String>{};
  List<HomeCell> cells = const [];
  List<NovelSearchFilter> filters = const [];
  final selections = <String, String>{};
  String? cursor;
  String? error;
  int generation = 0;
  bool loaded = false;
  bool loading = false;
  bool retryMore = false;

  void updateResultFilters() => results.updateFilters(filters, selections);
}
