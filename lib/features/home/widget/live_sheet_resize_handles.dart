import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Computes bounded `[min, initial, max]` height and width dimensions (in logical pixels) for
/// [LiveConnectionsSheet].
///
/// Guarantees `0 <= minHeight <= initialHeight <= maxHeight <= availableHeight` and
/// `0 <= minWidth <= initialWidth <= maxWidth <= availableWidth` across desktop, tablet, and mobile
/// viewports.
({
  double initialHeight,
  double minHeight,
  double maxHeight,
  double initialWidth,
  double minWidth,
  double maxWidth,
}) liveConnectionsSheetDimensions({
  required double availableWidth,
  required double availableHeight,
  double? persistedHeightFraction,
  double? persistedWidth,
}) {
  const minHeightFraction = 0.36;
  const maxHeightFraction = 0.95;
  const defaultHeightFraction = 0.76;
  const targetMinHeightPx = 270.0;
  const safeMinHeightPx = 180.0;

  const defaultWidthPx = 520.0;
  const desktopMinWidthPx = 340.0;
  const mobileMinWidthRatio = 0.75;
  const safeMinWidthPx = 240.0;

  final double minHeight;
  final double maxHeight;
  final double initialHeight;
  if (availableHeight <= 0) {
    minHeight = 0.0;
    maxHeight = 0.0;
    initialHeight = 0.0;
  } else {
    final rawMinFrac = math.min(minHeightFraction, targetMinHeightPx / availableHeight);
    final minFrac = math.min(1.0, math.max(rawMinFrac, math.min(1.0, safeMinHeightPx / availableHeight)));
    final maxFrac = math.min(1.0, math.max(maxHeightFraction, minFrac));
    final chosenFrac = (persistedHeightFraction ?? defaultHeightFraction).clamp(minFrac, maxFrac);
    minHeight = minFrac * availableHeight;
    maxHeight = maxFrac * availableHeight;
    initialHeight = chosenFrac * availableHeight;
  }

  final double minWidth;
  final double maxWidth;
  final double initialWidth;
  if (availableWidth <= 0) {
    minWidth = 0.0;
    maxWidth = 0.0;
    initialWidth = 0.0;
  } else {
    maxWidth = availableWidth;
    if (availableWidth <= safeMinWidthPx) {
      minWidth = availableWidth;
    } else {
      final targetMin = math.min(desktopMinWidthPx, availableWidth * mobileMinWidthRatio);
      minWidth = math.min(availableWidth, math.max(safeMinWidthPx, targetMin));
    }
    final defaultWidth = math.min(defaultWidthPx, maxWidth).clamp(minWidth, maxWidth);
    initialWidth = (persistedWidth ?? defaultWidth).clamp(minWidth, maxWidth);
  }

  return (
    initialHeight: initialHeight,
    minHeight: minHeight,
    maxHeight: maxHeight,
    initialWidth: initialWidth,
    minWidth: minWidth,
    maxWidth: maxWidth,
  );
}

enum LiveSheetResizeEdge { left, right, topLeft, topRight }


class LiveSheetTopResizeHandle extends StatefulWidget {
  const LiveSheetTopResizeHandle({
    required this.isDragging,
    required this.onVerticalDragStart,
    required this.onVerticalDragUpdate,
    required this.onVerticalDragEnd,
    required this.onVerticalDragCancel,
    required this.onDoubleTap,
  });

  final bool isDragging;
  final GestureDragStartCallback onVerticalDragStart;
  final GestureDragUpdateCallback onVerticalDragUpdate;
  final GestureDragEndCallback onVerticalDragEnd;
  final GestureDragCancelCallback onVerticalDragCancel;
  final VoidCallback onDoubleTap;

  @override
  State<LiveSheetTopResizeHandle> createState() => _TopResizeHandleState();
}

class _TopResizeHandleState extends State<LiveSheetTopResizeHandle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomSheetTheme = theme.bottomSheetTheme;
    final handleSize = bottomSheetTheme.dragHandleSize ?? const Size(32, 4);
    final active = _hovered || widget.isDragging;
    final baseColor = bottomSheetTheme.dragHandleColor ?? theme.colorScheme.onSurfaceVariant;
    final pillColor = baseColor.withValues(alpha: active ? 0.82 : 0.4);

    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: const ValueKey('live_sheet_top_drag_handle'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: widget.onVerticalDragStart,
        onVerticalDragUpdate: widget.onVerticalDragUpdate,
        onVerticalDragEnd: widget.onVerticalDragEnd,
        onVerticalDragCancel: widget.onVerticalDragCancel,
        onDoubleTap: widget.onDoubleTap,
        child: SizedBox(
          width: double.infinity,
          height: 30,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: widget.isDragging ? handleSize.width + 12 : handleSize.width,
              height: handleSize.height,
              decoration: BoxDecoration(
                color: pillColor,
                borderRadius: BorderRadius.circular(handleSize.height / 2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LiveSheetSideResizeHandle extends StatefulWidget {
  const LiveSheetSideResizeHandle({
    required this.handleKey,
    required this.alignLeft,
    required this.isDragging,
    required this.onHorizontalDragStart,
    required this.onHorizontalDragUpdate,
    required this.onHorizontalDragEnd,
    required this.onHorizontalDragCancel,
    required this.onDoubleTap,
  });

  final Key handleKey;
  final bool alignLeft;
  final bool isDragging;
  final GestureDragStartCallback onHorizontalDragStart;
  final GestureDragUpdateCallback onHorizontalDragUpdate;
  final GestureDragEndCallback onHorizontalDragEnd;
  final GestureDragCancelCallback onHorizontalDragCancel;
  final VoidCallback onDoubleTap;

  @override
  State<LiveSheetSideResizeHandle> createState() => _SideResizeHandleState();
}

class _SideResizeHandleState extends State<LiveSheetSideResizeHandle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomSheetTheme = theme.bottomSheetTheme;
    final active = _hovered || widget.isDragging;
    final baseColor = bottomSheetTheme.dragHandleColor ?? theme.colorScheme.onSurfaceVariant;
    final pillColor = active
        ? theme.colorScheme.primary.withValues(alpha: 0.85)
        : baseColor.withValues(alpha: 0.30);

    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: widget.handleKey,
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: widget.onHorizontalDragStart,
        onHorizontalDragUpdate: widget.onHorizontalDragUpdate,
        onHorizontalDragEnd: widget.onHorizontalDragEnd,
        onHorizontalDragCancel: widget.onHorizontalDragCancel,
        onDoubleTap: widget.onDoubleTap,
        child: Align(
          alignment: widget.alignLeft ? Alignment.centerLeft : Alignment.centerRight,
          child: Padding(
            padding: EdgeInsets.only(
              left: widget.alignLeft ? 3 : 0,
              right: widget.alignLeft ? 0 : 3,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: active ? 4.5 : 3.5,
              height: widget.isDragging ? 52 : (active ? 44 : 34),
              decoration: BoxDecoration(
                color: pillColor,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LiveSheetCornerResizeHandle extends StatelessWidget {
  const LiveSheetCornerResizeHandle({
    required this.handleKey,
    required this.cursor,
    required this.onPanStart,
    required this.onPanUpdate,
    required this.onPanEnd,
    required this.onPanCancel,
    required this.onDoubleTap,
  });

  final Key handleKey;
  final MouseCursor cursor;
  final GestureDragStartCallback onPanStart;
  final GestureDragUpdateCallback onPanUpdate;
  final GestureDragEndCallback onPanEnd;
  final GestureDragCancelCallback onPanCancel;
  final VoidCallback onDoubleTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: cursor,
      child: GestureDetector(
        key: handleKey,
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: onPanStart,
        onPanUpdate: onPanUpdate,
        onPanEnd: onPanEnd,
        onPanCancel: onPanCancel,
        onDoubleTap: onDoubleTap,
        child: const SizedBox.expand(),
      ),
    );
  }
}
