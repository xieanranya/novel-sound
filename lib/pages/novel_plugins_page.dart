import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../services/novel_plugins.dart';
import '../services/user_facing_error.dart';
import '../widgets/reorderable_row.dart';

Future<void> openNovelPlugins(
  BuildContext context, {
  NovelPluginRegistry? registry,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => NovelPluginsPage(registry: registry)),
);

class NovelPluginsPage extends StatefulWidget {
  const NovelPluginsPage({super.key, this.registry});

  final NovelPluginRegistry? registry;

  @override
  State<NovelPluginsPage> createState() => _NovelPluginsPageState();
}

class _NovelPluginsPageState extends State<NovelPluginsPage> {
  late final _registry = widget.registry ?? NovelPluginRegistry.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _run(_registry.load);
  }

  Future<void> _run(
    Future<void> Function() command, {
    bool showProgress = true,
  }) async {
    if (_busy) return;
    if (showProgress) setState(() => _busy = true);
    try {
      await command();
    } catch (error) {
      if (mounted) {
        _message(userFacingError(error));
      }
    } finally {
      if (showProgress && mounted) setState(() => _busy = false);
    }
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _importZip() => _run(() async {
    const group = XTypeGroup(
      label: 'ZIP',
      extensions: ['zip'],
      mimeTypes: ['application/zip', 'application/x-zip-compressed'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) return;
    final info = await _registry.inspectZip(file.path);
    if (!mounted) return;
    final name = info['name'] as String;
    final version = info['version'] as String;
    final hosts = (info['httpsHosts'] as List).cast<String>();
    final oldPublisher = info['resetPublisher'] as String?;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(oldPublisher == null ? '导入 $name' : '重置并导入 $name'),
        content: SingleChildScrollView(
          child: Text(
            [
              '${info['sourceId']} · $version',
              '签名公钥 ${info['publisher']}',
              if (oldPublisher != null) ...[
                '旧签名公钥 $oldPublisher',
                '继续将重置该插件的私有存储。书架、进度、书签和离线缓存会保留。',
              ],
              if (hosts.isNotEmpty) '可访问的站点',
              ...hosts,
            ].join('\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(oldPublisher == null ? '导入' : '重置并导入'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await _registry.installZip(
      file.path,
      info['fingerprint'] as String,
      resetPublisher: oldPublisher,
    );
    if (mounted) _message('已导入 $name $version');
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('书源插件')),
    body: ListenableBuilder(
      listenable: _registry,
      builder: (context, _) {
        final plugins = _registry.installedPlugins;
        return ReorderableListView.builder(
          padding: const EdgeInsets.all(16),
          buildDefaultDragHandles: false,
          proxyDecorator: (child, _, _) => ReorderableRowProxy(
            backgroundColor: Theme.of(context).scaffoldBackgroundColor,
            child: child,
          ),
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_registry.supportsZipPackages)
                FilledButton.icon(
                  onPressed: _busy ? null : _importZip,
                  icon: const Icon(Icons.folder_zip_outlined),
                  label: const Text('导入或更新插件 ZIP'),
                )
              else
                const ListTile(title: Text('此平台暂不可导入 ZIP 插件')),
            ],
          ),
          itemCount: plugins.length,
          onReorderItem: (oldIndex, newIndex) {
            if (oldIndex == newIndex) return;
            _run(
              () => _registry.reorderPlugin(
                plugins[oldIndex].id,
                plugins[newIndex].id,
              ),
              showProgress: false,
            );
          },
          itemBuilder: (context, index) {
            final plugin = plugins[index];
            return ListTile(
              key: ValueKey(plugin.id),
              leading: plugins.length < 2
                  ? const Icon(Icons.extension_outlined)
                  : ReorderableRowHandle(
                      index: index,
                      enabled: !_busy,
                      icon: Icons.drag_handle,
                      size: 40,
                      tooltip: '拖动排序 ${plugin.name}',
                    ),
              title: Text(plugin.name),
              subtitle: Text(
                '${plugin.version} · ZIP 插件${plugin.needsReimport ? ' · 待重新导入' : ''}',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!plugin.needsReimport && plugin.login != null) ...[
                    IconButton(
                      tooltip: '登录 ${plugin.name}',
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              final signedIn = await _registry.signIn(
                                plugin.id,
                                dark:
                                    Theme.of(context).brightness ==
                                    Brightness.dark,
                              );
                              if (signedIn && mounted) _message('已完成登录');
                            }),
                      icon: const Icon(Icons.login),
                    ),
                    IconButton(
                      tooltip: '退出 ${plugin.name} 的登录',
                      onPressed: _busy
                          ? null
                          : () => _run(() => _registry.clearLogin(plugin.id)),
                      icon: const Icon(Icons.logout),
                    ),
                  ],
                  IconButton(
                    tooltip: '卸载 ${plugin.name}',
                    onPressed: _busy
                        ? null
                        : () => _run(() => _registry.uninstall(plugin.id)),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            );
          },
        );
      },
    ),
  );
}
