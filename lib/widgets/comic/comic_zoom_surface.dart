import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// Claim two-finger gestures before a nested PageView can interpret the
/// first horizontal movement as a page turn. Leave single drags to the reader.
class _PinchRecognizer extends ScaleGestureRecognizer {
  @override
  void handleEvent(PointerEvent event) {
    super.handleEvent(event);
    if (event is PointerDownEvent && pointerCount >= 2) {
      resolve(GestureDisposition.accepted);
    }
  }
}

class ComicZoomSurface extends StatefulWidget {
  const ComicZoomSurface({
    super.key,
    required this.child,
    required this.identity,
  });
  final Widget child;
  final Object identity;

  @override
  State<ComicZoomSurface> createState() => _ComicZoomSurfaceState();
}

class _ComicZoomSurfaceState extends State<ComicZoomSurface> {
  double _scale = 1, _initial = 1;
  Offset _offset = Offset.zero, _anchor = Offset.zero;
  bool get _zoomed => _scale > 1;

  @override
  void didUpdateWidget(ComicZoomSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity != widget.identity) _reset();
  }

  void _reset() {
    _scale = _initial = 1;
    _offset = Offset.zero;
  }

  void _start(ScaleStartDetails details) {
    _initial = _scale;
    _anchor = (details.localFocalPoint - _offset) / _scale;
  }

  void _update(ScaleUpdateDetails details) {
    if (!_zoomed && details.pointerCount < 2) return;
    final size = context.size!;
    final scale = (_initial * details.scale).clamp(1.0, 4.0);
    final next = details.localFocalPoint - _anchor * scale;
    setState(() {
      _scale = scale;
      _offset = Offset(
        next.dx.clamp(size.width * (1 - scale), 0.0),
        next.dy.clamp(size.height * (1 - scale), 0.0),
      );
    });
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _PinchRecognizer:
              GestureRecognizerFactoryWithHandlers<_PinchRecognizer>(
                _PinchRecognizer.new,
                (recognizer) {
                  recognizer
                    ..onStart = _start
                    ..onUpdate = _update
                    ..onEnd = (_) {
                      if (_zoomed && _scale < 1.02) setState(_reset);
                    };
                },
              ),
        },
        child: ClipRect(
          child: Transform(
            key: const ValueKey('comic-inline-zoom'),
            transform: Matrix4.identity()
              ..translateByDouble(_offset.dx, _offset.dy, 0, 1)
              ..scaleByDouble(_scale, _scale, 1, 1),
            child: IgnorePointer(ignoring: _zoomed, child: widget.child),
          ),
        ),
      ),
      if (_zoomed)
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: IconButton.filledTonal(
              tooltip: '还原缩放',
              onPressed: () => setState(_reset),
              icon: const Icon(Icons.zoom_out_map_rounded),
            ),
          ),
        ),
    ],
  );
}
