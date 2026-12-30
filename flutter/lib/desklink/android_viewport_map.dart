import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/model.dart';

class ViewportMapGeometry {
  final Size desktop;
  final Size viewport;
  final Offset origin;
  const ViewportMapGeometry(this.desktop, this.viewport, this.origin);

  bool get visible =>
      !desktop.isEmpty &&
      desktop.isFinite &&
      !viewport.isEmpty &&
      viewport.isFinite &&
      origin.isFinite &&
      (desktop.width > viewport.width + 1 ||
          desktop.height > viewport.height + 1);

  Size get size => desktop * math.min(132 / desktop.width, 88 / desktop.height);

  Rect get window {
    final factor = size.width / desktop.width;
    return (Offset.zero & size)
        .intersect((-origin * factor) & (viewport * factor));
  }

  Offset panTo(Offset point) {
    double shift(
        double pos, double map, double full, double view, double start) {
      if (full <= view) return 0;
      return (view / 2 - pos * full / map).clamp(view - full, 0.0) - start;
    }

    return Offset(
      shift(point.dx, size.width, desktop.width, viewport.width, origin.dx),
      shift(point.dy, size.height, desktop.height, viewport.height, origin.dy),
    );
  }
}

class AndroidViewportMap extends StatefulWidget {
  final ViewportMapGeometry geometry;
  final ImageModel image;
  final void Function(double, double) panBy;
  const AndroidViewportMap(
      {super.key,
      required this.geometry,
      required this.image,
      required this.panBy});

  @override
  State<AndroidViewportMap> createState() => _AndroidViewportMapState();
}

class _AndroidViewportMapState extends State<AndroidViewportMap> {
  bool _open = true;
  Timer? _collapse;
  Offset _grab = Offset.zero;

  @override
  void initState() {
    super.initState();
    _scheduleCollapse();
  }

  void _scheduleCollapse() {
    _collapse?.cancel();
    _collapse = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _open = false);
    });
  }

  @override
  void dispose() {
    _collapse?.cancel();
    super.dispose();
  }

  void _move(Offset point) {
    final delta = widget.geometry.panTo(point - _grab);
    widget.panBy(delta.dx, delta.dy);
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.geometry;
    if (!_open) {
      return Semantics(
        label: '打开桌面小地图',
        button: true,
        child: GestureDetector(
          onTap: () {
            setState(() => _open = true);
            _scheduleCollapse();
          },
          behavior: HitTestBehavior.opaque,
          child: const DecoratedBox(
            decoration:
                BoxDecoration(color: Color(0xC422242A), shape: BoxShape.circle),
            child: Padding(
                padding: EdgeInsets.all(10),
                child: Icon(Icons.map_outlined, color: Colors.white, size: 18)),
          ),
        ),
      );
    }

    return Semantics(
      label: '桌面小地图，点按定位或拖动蓝框',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _collapse?.cancel(),
        onTapCancel: _scheduleCollapse,
        onTapUp: (e) {
          _grab = Offset.zero;
          _move(e.localPosition);
          _scheduleCollapse();
        },
        onPanStart: (e) {
          _collapse?.cancel();
          _grab = g.window.contains(e.localPosition)
              ? e.localPosition - g.window.center
              : Offset.zero;
          _move(e.localPosition);
        },
        onPanUpdate: (e) => _move(e.localPosition),
        onPanCancel: _scheduleCollapse,
        onPanEnd: (_) => _scheduleCollapse(),
        child: RepaintBoundary(
          child: SizedBox.fromSize(
            size: g.size,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Stack(fit: StackFit.expand, children: [
                const ColoredBox(color: Color(0xFF172033)),
                AnimatedBuilder(
                  animation: widget.image,
                  builder: (_, __) => RawImage(
                    image: widget.image.image,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.low,
                  ),
                ),
                const ColoredBox(color: Color(0x59000000)),
                Positioned.fromRect(
                    rect: g.window,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(
                            color: const Color(0xFF82D5FF), width: 2),
                        color: const Color(0x303B82F6),
                      ),
                    )),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
