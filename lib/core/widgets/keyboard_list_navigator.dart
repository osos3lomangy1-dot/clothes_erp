import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared keyboard navigation wrapper for desktop list/table screens:
/// - `F2` / `Ctrl+F`: focuses [searchFocusNode]
/// - `↑` / `↓` / `←` / `→`: moves selection via [onMove] or focus traversal
/// - `Enter`: activates the currently selected item via [onActivate]
/// - `Esc`: triggers [onEscape] or unfocuses/clears search
class KeyboardListNavigator extends StatelessWidget {
  final Widget child;
  final FocusNode? searchFocusNode;
  final void Function(int delta)? onMove;
  final VoidCallback? onActivate;
  final VoidCallback? onEscape;

  const KeyboardListNavigator({
    super.key,
    required this.child,
    this.searchFocusNode,
    this.onMove,
    this.onActivate,
    this.onEscape,
  });

  void _moveFocus(BuildContext context, int delta) {
    if (onMove != null) {
      onMove!(delta);
      return;
    }
    final scope = FocusScope.of(context);
    if (delta > 0) {
      scope.nextFocus();
    } else {
      scope.previousFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        if (searchFocusNode != null)
          const SingleActivator(LogicalKeyboardKey.f2): () =>
              searchFocusNode!.requestFocus(),
        if (searchFocusNode != null)
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
              searchFocusNode!.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveFocus(context, 1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _moveFocus(context, 1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveFocus(context, -1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _moveFocus(context, -1),
        const SingleActivator(LogicalKeyboardKey.enter): ?onActivate,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (onEscape != null) {
            onEscape!();
          } else {
            FocusManager.instance.primaryFocus?.unfocus();
            if (Navigator.canPop(context)) {
              Navigator.of(context).maybePop();
            }
          }
        },
      },
      child: Focus(
        autofocus: false,
        child: child,
      ),
    );
  }
}
