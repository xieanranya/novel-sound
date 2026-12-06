import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/novel_filter.dart';
import '../../services/home_daily_quote.dart';
import '../search/novel_filter_bar.dart';
import '../search/novel_filter_strip.dart';
import 'home_design.dart';
import 'home_sheet.dart';

/// Shows the active novel filters and opens the full set of options.
class NovelHomeFilterBar extends StatelessWidget {
  const NovelHomeFilterBar({
    super.key,
    required this.filters,
    required this.selections,
    required this.onSelect,
    required this.onClear,
    this.dailyQuote,
  });

  final List<NovelSearchFilter> filters;
  final Map<String, String> selections;
  final void Function(NovelSearchFilter filter, String value) onSelect;
  final VoidCallback onClear;
  final HomeDailyQuote? dailyQuote;

  Widget _optionPill(
    NovelSearchFilter filter,
    NovelSearchFilterOption option, {
    VoidCallback? onChanged,
  }) {
    final current = selections[filter.id] ?? '';
    final isAll = option.id == 'all';
    final active = isAll ? current.isEmpty : current == option.id;
    return Semantics(
      selected: active,
      child: NovelFilterPill(
        label: option.title,
        active: active,
        onTap: () {
          onSelect(filter, (isAll || current == option.id) ? '' : option.id);
          onChanged?.call();
        },
      ),
    );
  }

  void _openFilters(BuildContext context) {
    unawaited(
      showHomeSheet<void>(
        context: context,
        title: '全部筛选',
        children: [
          StatefulBuilder(
            builder: (context, setSheetState) {
              void refresh() => setSheetState(() {});

              final theme = Theme.of(context);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      onPressed: selections.isEmpty
                          ? null
                          : () {
                              onClear();
                              refresh();
                            },
                      child: const Text('清除筛选'),
                    ),
                  ),
                  for (final filter in filters)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(filter.title, style: theme.textTheme.titleSmall),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final option in filter.options)
                                _optionPill(filter, option, onChanged: refresh),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtersById = {for (final filter in filters) filter.id: filter};
    final selectedPills = <Widget>[];
    for (final entry in selections.entries) {
      final filter = filtersById[entry.key];
      if (filter == null) continue;
      final option = filter.options
          .where((option) => option.id == entry.value)
          .firstOrNull;
      if (option != null) selectedPills.add(_optionPill(filter, option));
    }

    return Row(
      children: [
        Expanded(
          child: selectedPills.isEmpty
              ? _HomeQuoteLine(quote: dailyQuote ?? HomeDailyQuote.instance)
              : NovelFilterStrip(
                  pills: selectedPills,
                  scrollKey: const ValueKey('novel-home-selected-filters'),
                  endFadeKey: const ValueKey('novel-home-filter-end-fade'),
                  fadeLeading: false,
                  padding: const EdgeInsetsDirectional.only(
                    end: NovelFilterStrip.fadeWidth,
                  ),
                ),
        ),
        IconButton(
          tooltip: '全部筛选',
          icon: const Icon(LucideIcons.chevron_down, size: 18),
          onPressed: () => _openFilters(context),
        ),
      ],
    );
  }
}

class _HomeQuoteLine extends StatefulWidget {
  const _HomeQuoteLine({required this.quote});

  final HomeDailyQuote quote;

  @override
  State<_HomeQuoteLine> createState() => _HomeQuoteLineState();
}

class _HomeQuoteLineState extends State<_HomeQuoteLine> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _refresh();
  }

  @override
  void didUpdateWidget(covariant _HomeQuoteLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.quote != widget.quote) _refresh();
  }

  void _refresh() => unawaited(widget.quote.refresh());

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: widget.quote.text,
    builder: (context, sentence, _) => Padding(
      padding: const EdgeInsetsDirectional.only(start: 4, end: 8),
      child: Text(
        sentence,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 13, color: HomePalette.of(context).muted),
      ),
    ),
  );
}
