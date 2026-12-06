import 'package:material_ui/material_ui.dart';

class ReorderableRowProxy extends InheritedWidget {
  ReorderableRowProxy({
    super.key,
    required Color backgroundColor,
    required Widget child,
  }) : super(
         child: Material(color: backgroundColor, child: child),
       );

  @override
  bool updateShouldNotify(ReorderableRowProxy oldWidget) => false;
}

class ReorderableRowHandle extends StatelessWidget {
  const ReorderableRowHandle({
    super.key,
    required this.index,
    required this.icon,
    this.size,
    this.enabled = true,
    this.tooltip,
  });

  final int index;
  final IconData icon;
  final double? size;
  final bool enabled;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final dragging =
        context.dependOnInheritedWidgetOfExactType<ReorderableRowProxy>() !=
        null;
    final handle = DecoratedBox(
      decoration: BoxDecoration(
        color: dragging
            ? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08)
            : null,
        borderRadius: BorderRadius.circular(6),
      ),
      child: SizedBox.square(dimension: size, child: Icon(icon)),
    );
    final label = tooltip;
    return ReorderableDragStartListener(
      index: index,
      enabled: enabled,
      child: label == null ? handle : Tooltip(message: label, child: handle),
    );
  }
}
