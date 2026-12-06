import 'media_item.dart';
import 'shelf_identity.dart';

/// A single-select filter group declared by a novel plugin for search or
/// category results.
class NovelSearchFilter {
  const NovelSearchFilter(
    this.id,
    this.title,
    this.field,
    this.options, {
    this.categories,
  });

  final String id;
  final String title;

  /// Null means the plugin applies the selected option on its endpoint.
  final String? field;
  final List<NovelSearchFilterOption> options;

  /// Search categories that offer this group. Legacy groups apply to
  /// comprehensive and novel searches.
  final Set<String>? categories;

  bool appliesToSearch(String category) =>
      categories?.contains(category) ??
      (category == 'general' || category == 'book');

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    if (field != null) 'field': field,
    if (categories != null) 'categories': categories!.toList(),
    'options': [
      for (final option in options)
        {
          'id': option.id,
          'title': option.title,
          if (option.min != null) 'min': option.min,
          if (option.max != null) 'max': option.max,
        },
    ],
  };

  bool matches(MediaItem item, NovelSearchFilterOption option) {
    final value = switch (field) {
      'score' => item.score,
      'creationStatus' => item.creationStatus < 0 ? null : item.creationStatus,
      'wordNumber' => item.wordNumber > 0 ? item.wordNumber : null,
      _ => null,
    };
    return value != null &&
        (option.min == null || value >= option.min!) &&
        (option.max == null || value < option.max!);
  }
}

/// One selectable option inside a [NovelSearchFilter] group.
class NovelSearchFilterOption {
  const NovelSearchFilterOption(this.id, this.title, this.min, this.max);

  final String id;
  final String title;
  final num? min;
  final num? max;
}

/// Parses plugin-supplied filter groups (`searchFilters` or category `filters`).
List<NovelSearchFilter> parseNovelFilters(Object? raw, {required bool native}) {
  if (raw is! List) return const [];
  final filters = <NovelSearchFilter>[];
  final ids = <String>{};
  for (final row in raw.take(8)) {
    if (row is! Map) continue;
    final id = _filterText(row['id']);
    final title = _filterText(row['title']).trim();
    final field = row['field'];
    final options = row['options'];
    final categories = row['categories'];
    if (!ShelfIdentity.isValidContentId(id) ||
        id.length > 32 ||
        title.isEmpty ||
        title.length > 32 ||
        (field == null
            ? native
            : !const {
                'score',
                'creationStatus',
                'wordNumber',
              }.contains(field)) ||
        options is! List ||
        !ids.add(id)) {
      continue;
    }
    final parsed = <NovelSearchFilterOption>[];
    final optionIds = <String>{};
    for (final option in options.take(256)) {
      if (option is! Map) continue;
      final optionId = _filterText(option['id']);
      final label = _filterText(option['title']).trim();
      final lower = option['min'];
      final upper = option['max'];
      if (!ShelfIdentity.isValidContentId(optionId) ||
          optionId.length > 32 ||
          label.isEmpty ||
          label.length > 32 ||
          (lower != null && (lower is! num || !lower.isFinite)) ||
          (upper != null && (upper is! num || !upper.isFinite)) ||
          (field != null && lower == null && upper == null) ||
          (lower is num && upper is num && lower >= upper) ||
          !optionIds.add(optionId)) {
        continue;
      }
      parsed.add(
        NovelSearchFilterOption(optionId, label, lower as num?, upper as num?),
      );
    }
    if (parsed.isNotEmpty) {
      filters.add(
        NovelSearchFilter(
          id,
          title,
          field as String?,
          List.unmodifiable(parsed),
          categories: categories is List
              ? Set.unmodifiable(categories.take(6).whereType<String>())
              : null,
        ),
      );
    }
  }
  return List.unmodifiable(filters);
}

/// Returns only selected options handled remotely by the plugin endpoint.
Map<String, String> remoteNovelFilterSelections(
  List<NovelSearchFilter> filters,
  Map<String, String> selections,
) => {
  for (final filter in filters)
    if (filter.field == null) filter.id: ?selections[filter.id],
};

/// Whether [item] satisfies every active local (`field != null`) filter.
bool matchesLocalNovelFilters(
  MediaItem item,
  List<NovelSearchFilter> filters,
  Map<String, String> selections,
) {
  for (final filter in filters) {
    if (filter.field == null) continue;
    final value = selections[filter.id];
    if (value == null) continue;
    final option = filter.options
        .where((option) => option.id == value)
        .firstOrNull;
    if (option != null && !filter.matches(item, option)) return false;
  }
  return true;
}

/// Drops any stored selection whose filter group or option disappeared.
void reconcileNovelFilterSelections(
  List<NovelSearchFilter> filters,
  Map<String, String> selections,
) {
  final byId = {for (final filter in filters) filter.id: filter};
  selections.removeWhere((id, optionId) {
    final filter = byId[id];
    return filter == null ||
        !filter.options.any((option) => option.id == optionId);
  });
}

String _filterText(Object? value) => value is String ? value : '';
