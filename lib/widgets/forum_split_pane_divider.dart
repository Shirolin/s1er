import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

class _ResizePaneIntent extends Intent {
  const _ResizePaneIntent(this.delta);

  final double delta;
}

/// Vertical divider with a draggable and keyboard-adjustable resize handle
/// between forum list/detail panes.
class ForumSplitPaneDivider extends StatefulWidget {
  const ForumSplitPaneDivider({
    super.key,
    required this.onDragDelta,
  });

  final ValueChanged<double> onDragDelta;

  static const double hitWidth = 8;
  static const double keyboardStep = 24;
  static const double keyboardCoarseStep = 72;

  @override
  State<ForumSplitPaneDivider> createState() => _ForumSplitPaneDividerState();
}

class _ForumSplitPaneDividerState extends State<ForumSplitPaneDivider> {
  static const Map<ShortcutActivator, Intent> _shortcuts = {
    SingleActivator(LogicalKeyboardKey.arrowLeft):
        _ResizePaneIntent(-ForumSplitPaneDivider.keyboardStep),
    SingleActivator(LogicalKeyboardKey.arrowRight):
        _ResizePaneIntent(ForumSplitPaneDivider.keyboardStep),
    SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
        _ResizePaneIntent(-ForumSplitPaneDivider.keyboardCoarseStep),
    SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
        _ResizePaneIntent(ForumSplitPaneDivider.keyboardCoarseStep),
  };

  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: '调整分栏宽度',
      hint: '使用左右方向键调整宽度',
      onIncrease: () => widget.onDragDelta(ForumSplitPaneDivider.keyboardStep),
      onDecrease: () => widget.onDragDelta(-ForumSplitPaneDivider.keyboardStep),
      child: SizedBox(
        width: ForumSplitPaneDivider.hitWidth,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.resizeColumn,
          shortcuts: _shortcuts,
          actions: <Type, Action<Intent>>{
            _ResizePaneIntent: CallbackAction<_ResizePaneIntent>(
              onInvoke: (intent) {
                widget.onDragDelta(intent.delta);
                return null;
              },
            ),
          },
          onShowFocusHighlight: (focused) {
            if (_focused != focused) {
              setState(() => _focused = focused);
            }
          },
          child: ColoredBox(
            color: _focused
                ? scheme.primary.withValues(alpha: S1Alpha.subtle)
                : Colors.transparent,
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                Center(
                  child: VerticalDivider(
                    width: _focused ? 3 : 1,
                    thickness: _focused ? 3 : 1,
                    color: _focused ? scheme.primary : scheme.outlineVariant,
                  ),
                ),
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragUpdate: (details) {
                      widget.onDragDelta(details.delta.dx);
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
