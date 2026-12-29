import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/s1_haptics.dart';

/// Clickable region without Material splash; shows hand cursor on desktop/web
/// and supports keyboard focus, activation, and button semantics.
class S1ClickRegion extends StatefulWidget {
  const S1ClickRegion({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.behavior,
    this.haptic = true,
    this.semanticLabel,
    this.excludeFromSemantics = false,
    this.focusBorderRadius,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final HitTestBehavior? behavior;

  /// When true (default), tap fires [S1Haptics.selection] and long-press
  /// fires [S1Haptics.medium].
  final bool haptic;

  /// Optional accessible label for the default button semantics node.
  ///
  /// When provided, child semantics are excluded so the label is announced
  /// cleanly without duplicating descendant text.
  final String? semanticLabel;

  /// Suppresses the default [Semantics] button wrapper when a call site
  /// already provides its own [Semantics] node.
  final bool excludeFromSemantics;

  /// Optional border radius for the keyboard focus indicator.
  final BorderRadiusGeometry? focusBorderRadius;

  @override
  State<S1ClickRegion> createState() => _S1ClickRegionState();
}

class _S1ClickRegionState extends State<S1ClickRegion> {
  bool _showFocusHighlight = false;

  @override
  Widget build(BuildContext context) {
    final isInteractive = widget.onTap != null || widget.onLongPress != null;
    if (!isInteractive) {
      return MouseRegion(
        cursor: MouseCursor.defer,
        child: GestureDetector(
          behavior: widget.behavior,
          child: widget.child,
        ),
      );
    }

    final tap = widget.haptic ? S1Haptics.wrapTap(widget.onTap) : widget.onTap;
    final longPress = widget.haptic
        ? S1Haptics.wrapLongPress(widget.onLongPress)
        : widget.onLongPress;
    final scheme = Theme.of(context).colorScheme;

    Widget content = widget.child;
    if (_showFocusHighlight) {
      content = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border.all(color: scheme.primary, width: 2),
          borderRadius: widget.focusBorderRadius ?? S1Shape.extraSmall,
        ),
        child: content,
      );
    }

    Widget result = FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowFocusHighlight: (focused) {
        if (_showFocusHighlight != focused) {
          setState(() => _showFocusHighlight = focused);
        }
      },
      actions: tap != null
          ? <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  tap();
                  return null;
                },
              ),
            }
          : null,
      child: GestureDetector(
        onTap: tap,
        onLongPress: longPress,
        behavior: widget.behavior,
        child: content,
      ),
    );

    if (!widget.excludeFromSemantics && widget.onTap != null) {
      result = Semantics(
        container: true,
        button: true,
        label: widget.semanticLabel,
        excludeSemantics: widget.semanticLabel != null,
        child: result,
      );
    }

    return result;
  }
}
