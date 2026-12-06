import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/novel_filter.dart';
import 'novel_filter_strip.dart';

/// A single scrolling row of filters with a fixed reset button.
class NovelFilterBar extends StatelessWidget {
  const NovelFilterBar({
    super.key,
    required this.filters,
    required this.selections,
    required this.onSelect,
    required this.onClear,
    this.leadingTag,
  });

  static const _rowHeight = 44.0;

  final List<NovelSearchFilter> filters;
  final Map<String, String> selections;
  final void Function(NovelSearchFilter filter, String value) onSelect;
  final VoidCallback onClear;
  final String? leadingTag;

  @override
  Widget build(BuildContext context) {
    if (filters.isEmpty && leadingTag == null) {
      return const SizedBox.shrink();
    }
    final tag = leadingTag;
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _rowHeight),
        child: Row(
          children: [
            Expanded(
              child: NovelFilterStrip(
                scrollKey: const Key('novel-filter-scroll'),
                pills: [
                  if (tag != null)
                    NovelFilterPill(
                      label: '分类 $tag',
                      active: true,
                      onTap: null,
                    ),
                  for (final filter in filters) _menu(context, filter),
                ],
              ),
            ),
            if (selections.isNotEmpty || tag != null)
              IconButton(
                tooltip: '清除筛选',
                style: IconButton.styleFrom(
                  minimumSize: const Size.square(_rowHeight),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(
                  CupertinoIcons.arrow_counterclockwise,
                  size: 18,
                ),
                onPressed: onClear,
              ),
          ],
        ),
      ),
    );
  }

  Widget _menu(BuildContext context, NovelSearchFilter filter) {
    final current = selections[filter.id] ?? '';
    final allOption = filter.options
        .where((option) => option.id == 'all')
        .firstOrNull;
    final values = {
      '': allOption?.title ?? filter.title,
      for (final option in filter.options)
        if (option.id != 'all') option.id: option.title,
    };
    final label =
        current.isEmpty ? filter.title : (values[current] ?? filter.title);
    return NovelFilterPill(
      label: label,
      active: current.isNotEmpty && values.containsKey(current),
      icon: CupertinoIcons.chevron_down,
      onTap: () async {
        final picked = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          builder: (sheetContext) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final option in values.entries)
                  ListTile(
                    title: Text(option.value),
                    selected: option.key == current,
                    trailing: option.key == current
                        ? const Icon(CupertinoIcons.checkmark_alt)
                        : null,
                    onTap: () => Navigator.pop(sheetContext, option.key),
                  ),
              ],
            ),
          ),
        );
        if (picked != null) onSelect(filter, picked);
      },
    );
  }
}

/// One rounded pill button used inside [NovelFilterBar].
class NovelFilterPill extends StatelessWidget {
  const NovelFilterPill({
    super.key,
    required this.label,
    required this.active,
    this.icon,
    required this.onTap,
  });

  final String label;
  final bool active;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? scheme.primary.withValues(alpha: 0.16)
              : scheme.onSurface.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (icon != null) ...[
              const SizedBox(width: 4),
              Icon(
                icon,
                size: 12,
                color: active ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
