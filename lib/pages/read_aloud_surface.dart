import 'dart:math' as math;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../widgets/app_motion.dart';
import '../widgets/home/home_design.dart';
import '../widgets/theme_backdrop.dart';
import '../widgets/wenku/wenku_glass.dart' show LiquidGlass;

/// The player's status bar is normally light on artwork. Full-page tools
/// need to use their own canvas brightness when they cover that artwork.
class ReadAloudPageBackdrop extends StatelessWidget {
  const ReadAloudPageBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark =
        ThemeData.estimateBrightnessForColor(HomePalette.of(context).canvas) ==
        Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(statusBarColor: Colors.transparent),
      child: ThemeBackdrop(child: child),
    );
  }
}

/// showDialog captures InheritedTheme, so a popup follows the originating
/// drawer even when opened in the root navigator.
class ReadAloudSurfaceStyle extends InheritedTheme {
  const ReadAloudSurfaceStyle({
    super.key,
    required this.eink,
    required this.liquid,
    required super.child,
  });

  final bool eink, liquid;

  static ReadAloudSurfaceStyle? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReadAloudSurfaceStyle>();

  @override
  bool updateShouldNotify(ReadAloudSurfaceStyle oldWidget) =>
      oldWidget.eink != eink || oldWidget.liquid != liquid;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      ReadAloudSurfaceStyle(eink: eink, liquid: liquid, child: child);
}

/// A single material layer for drawers and nested dialogs. No additional
/// backdrop filters are placed behind the controls or individual rows.
class ReadAloudSurface extends StatelessWidget {
  const ReadAloudSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final style = ReadAloudSurfaceStyle.maybeOf(context);
    final colors = Theme.of(context).colorScheme;
    final eink = style?.eink == true;
    final contrast = MediaQuery.highContrastOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (!eink &&
        !contrast &&
        style?.liquid == true &&
        AppMotion.enabled(context)) {
      return LiquidGlass(
        radius: radius,
        blur: 9,
        thickness: 26,
        tintColor: colors.surface,
        tintOpacity: dark ? .82 : .75,
        padding: padding,
        preserveOptics: true,
        child: child,
      );
    }
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: eink || contrast
            ? BorderSide(color: colors.onSurface)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );
  }
}

/// Uses bounded width instead of intrinsic sizing so responsive selectors,
/// text fields and scrollable lists can share the same dialog.
class ReadAloudDialog extends StatelessWidget {
  const ReadAloudDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.scrollable = true,
  });

  final Widget title, content;
  final List<Widget> actions;
  // False for dialogs with a separately scrollable body and a fixed header.
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasActions = actions.isNotEmpty;
    final compact = MediaQuery.sizeOf(context).height < 500;
    final header = Padding(
      padding: EdgeInsets.fromLTRB(20, compact ? 8 : 20, 20, 0),
      child: Semantics(
        header: true,
        namesRoute: true,
        child: DefaultTextStyle(
          style: theme.textTheme.titleLarge!.copyWith(
            fontSize: 19,
            fontWeight: FontWeight.w600,
            color: colors.onSurface,
          ),
          child: title,
        ),
      ),
    );
    final body = Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        compact ? 8 : 16,
        20,
        hasActions || compact ? 8 : 22,
      ),
      child: DefaultTextStyle(
        style: theme.textTheme.bodyMedium!.copyWith(color: colors.onSurface),
        child: content,
      ),
    );
    final buttons = Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: actions,
      ),
    );
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.symmetric(
        horizontal: 16,
        vertical: compact ? 8 : 20,
      ),
      constraints: const BoxConstraints(maxWidth: 420),
      child: ReadAloudSurface(
        child: LayoutBuilder(
          builder: (context, bounds) {
            // Keep all actions reachable above the soft keyboard.
            final short =
                bounds.maxHeight < MediaQuery.textScalerOf(context).scale(260);
            if (short || scrollable) {
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [header, body, if (hasActions) buttons],
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                Flexible(child: body),
                if (hasActions) buttons,
              ],
            );
          },
        ),
      ),
    );
  }
}

class ReadAloudSegments<T> extends StatelessWidget {
  const ReadAloudSegments({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.keyFor,
  });

  final T? value;
  final Map<T, String> items;
  final ValueChanged<T>? onChanged;
  final Key? Function(T)? keyFor;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final eink = ReadAloudSurfaceStyle.maybeOf(context)?.eink == true;
    final motion = !eink && AppMotion.enabled(context);
    final label = theme.textTheme.labelLarge!.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
    );
    final entries = items.entries.toList();
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final widths = [
      for (final entry in entries)
        math.max(
          48.0,
          (painter
                    ..text = TextSpan(text: entry.value, style: label)
                    ..layout())
                  .width
                  .ceilToDouble() +
              16,
        ),
    ];
    painter.dispose();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: eink ? colors.surface : colors.onSurface.withValues(alpha: .065),
        border: Border.all(
          color: eink
              ? colors.onSurface
              : colors.onSurface.withValues(alpha: .08),
        ),
        borderRadius: BorderRadius.circular(17),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final total = widths.reduce((a, b) => a + b);
            final available = constraints.hasBoundedWidth
                ? constraints.maxWidth
                : total;
            // Prefer a single row with extra room for longer titles. Use a
            // balanced grid when localized labels or text scaling need more.
            final columns = total <= available
                ? entries.length
                : (entries.length >= 4 &&
                          available >= 2 * widths.reduce(math.max)
                      ? 2
                      : 1);
            final equal = available / columns;
            final even =
                columns != entries.length || widths.every((w) => w <= equal);
            return Wrap(
              children: [
                for (var i = 0; i < entries.length; i++)
                  SizedBox(
                    width: even
                        ? equal
                        : widths[i] + (available - total) / columns,
                    child: ChoiceChip(
                      key: keyFor?.call(entries[i].key),
                      showCheckmark: false,
                      side: BorderSide.none,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                      backgroundColor: Colors.transparent,
                      selectedColor: colors.primary,
                      padding: EdgeInsets.zero,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.standard,
                      chipAnimationStyle: motion
                          ? null
                          : ChipAnimationStyle(
                              selectAnimation: AnimationStyle.noAnimation,
                              enableAnimation: AnimationStyle.noAnimation,
                            ),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Center(
                          heightFactor: 1,
                          child: Text(
                            entries[i].value,
                            textAlign: TextAlign.center,
                            style: label.copyWith(
                              color: onChanged == null
                                  ? theme.disabledColor
                                  : entries[i].key == value
                                  ? colors.onPrimary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      selected: entries[i].key == value,
                      onSelected: onChanged == null
                          ? null
                          : (_) => onChanged!(entries[i].key),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
