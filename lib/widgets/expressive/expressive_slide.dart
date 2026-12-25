import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:material_ui/material_ui.dart';
import 'expressive_motion.dart';

typedef SlideCommand = ({String label, IconData icon, VoidCallback run});

/// Sliding only reveals actions. The original callbacks still own confirmation.
class ExpressiveSlide extends StatelessWidget {
  const ExpressiveSlide({
    super.key,
    required this.child,
    required this.commands,
    this.destructiveLast = false,
    this.enabled = true,
  });
  final Widget child;
  final List<SlideCommand> commands;
  final bool destructiveLast;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled || !expressiveControls(context)) return child;
    final c = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        return ClipRect(
          child: Slidable(
            endActionPane: ActionPane(
              extentRatio: (commands.length * 76 / box.maxWidth).clamp(
                .12,
                .82,
              ),
              motion: const DrawerMotion(),
              children: [
                for (final (index, action) in commands.indexed)
                  CustomSlidableAction(
                    padding: EdgeInsets.zero,
                    borderRadius: BorderRadius.circular(18),
                    backgroundColor:
                        destructiveLast && index == commands.length - 1
                        ? c.errorContainer
                        : index.isEven
                        ? c.secondaryContainer
                        : c.tertiaryContainer,
                    foregroundColor:
                        destructiveLast && index == commands.length - 1
                        ? c.onErrorContainer
                        : index.isEven
                        ? c.onSecondaryContainer
                        : c.onTertiaryContainer,
                    onPressed: (_) => action.run(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(action.icon, size: 21),
                          const SizedBox(height: 4),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(action.label, maxLines: 1),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            child: child,
          ),
        );
      },
    );
  }
}
