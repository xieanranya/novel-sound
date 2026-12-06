import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import '../home/home_design.dart';

/// Keeps controls on one line and softens only the edges that overflow.
class NovelFilterStrip extends StatefulWidget {
  const NovelFilterStrip({
    super.key,
    required this.pills,
    required this.scrollKey,
    this.endFadeKey = const ValueKey('novel-filter-end-fade'),
    this.fadeLeading = true,
    this.padding = EdgeInsets.zero,
    this.spacing = 6,
  });

  static const fadeWidth = 24.0;

  final List<Widget> pills;
  final Key scrollKey;
  final Key endFadeKey;
  final bool fadeLeading;
  final EdgeInsetsGeometry padding;
  final double spacing;

  @override
  State<NovelFilterStrip> createState() => _NovelFilterStripState();
}

class _NovelFilterStripState extends State<NovelFilterStrip> {
  static final _edgeBlur = ImageFilter.blur(sigmaX: 1, sigmaY: 1);

  final _scroll = ScrollController(keepScrollOffset: false);
  var _overflow = (start: false, end: false);

  bool _updateEdges(ScrollMetrics metrics) {
    final overflow = (
      start: metrics.extentBefore > 0.5,
      end: metrics.extentAfter > 0.5,
    );
    if (overflow != _overflow) setState(() => _overflow = overflow);
    return false;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    final palette = HomePalette.of(context);
    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) => _updateEdges(notification.metrics),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) =>
                _updateEdges(notification.metrics),
            child: ScrollConfiguration(
              behavior: behavior.copyWith(
                scrollbars: false,
                dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
              ),
              child: SingleChildScrollView(
                key: widget.scrollKey,
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                padding: widget.padding,
                child: Row(spacing: widget.spacing, children: widget.pills),
              ),
            ),
          ),
        ),
        if (widget.fadeLeading && _overflow.start)
          _fade(
            palette,
            start: true,
            key: const ValueKey('novel-filter-start-fade'),
          ),
        if (_overflow.end) _fade(palette, start: false, key: widget.endFadeKey),
      ],
    );
  }

  Widget _fade(HomePalette palette, {required bool start, required Key key}) =>
      PositionedDirectional(
        top: 0,
        bottom: 0,
        start: start ? 0 : null,
        end: start ? null : 0,
        width: NovelFilterStrip.fadeWidth,
        child: IgnorePointer(
          child: ClipRect(
            child: BackdropFilter(
              enabled: !palette.eink,
              filter: _edgeBlur,
              child: DecoratedBox(
                key: key,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: start
                        ? AlignmentDirectional.centerEnd
                        : AlignmentDirectional.centerStart,
                    end: start
                        ? AlignmentDirectional.centerStart
                        : AlignmentDirectional.centerEnd,
                    colors: [
                      palette.canvas.withValues(alpha: 0),
                      palette.canvas,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
