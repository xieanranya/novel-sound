import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/app_theme.dart';
import '../liquid_theme_reveal.dart';
import 'home_design.dart';

enum HomeThemeToggleStyle { icon, pill, desktop }

/// The appearance shortcut on the home header.
///
/// The reveal is the same one the rest of the app uses: it hands the current
/// frame to the painter and swaps the theme behind the clip.
class HomeThemeToggle extends StatelessWidget {
  const HomeThemeToggle({super.key, this.style = HomeThemeToggleStyle.icon});

  final HomeThemeToggleStyle style;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final target = Theme.of(context).brightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    final label = target == Brightness.dark ? '切换到深色主题' : '切换到浅色主题';
    final icon = Icon(
      target == Brightness.dark ? LucideIcons.moon : LucideIcons.sun,
      size: style == HomeThemeToggleStyle.icon ? 19 : 15,
      color: palette.ink,
    );
    void toggle() {
      LiquidThemeReveal.setOrigin(context);
      unawaited(setAppAppearance(mode: target == Brightness.dark ? ThemeMode.dark : ThemeMode.light));
    }

    const buttonKey = Key('home_theme_button');
    if (style == HomeThemeToggleStyle.desktop) {
      return Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Semantics(
          label: label,
          child: OutlinedButton.icon(
            key: buttonKey,
            onPressed: toggle,
            style: OutlinedButton.styleFrom(
              foregroundColor: palette.ink,
              backgroundColor: palette.surface,
              side: BorderSide(color: palette.line),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            icon: icon,
            label: const Text(
              '主题',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ),
        ),
      );
    }
    final isPill = style == HomeThemeToggleStyle.pill;
    final radius = BorderRadius.circular(isPill ? 20 : 18);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: HomePressable(
        key: buttonKey,
        semanticLabel: label,
        borderRadius: radius,
        onTap: toggle,
        child: isPill
            ? Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: palette.searchBar,
                  borderRadius: radius,
                ),
                child: Row(
                  children: [
                    icon,
                    const SizedBox(width: 5),
                    Text(
                      '主题',
                      style: TextStyle(fontSize: 13, color: palette.ink),
                    ),
                  ],
                ),
              )
            : SizedBox.square(dimension: 36, child: icon),
      ),
    );
  }
}
