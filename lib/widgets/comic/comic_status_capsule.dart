import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../home/home_design.dart';

/// Page numbers are relative to the current chapter, even in a joined strip.
class ComicStatusCapsule extends StatefulWidget {
  const ComicStatusCapsule({
    super.key,
    required this.page,
    required this.count,
  });

  final int page;
  final int count;

  @override
  State<ComicStatusCapsule> createState() => _ComicStatusCapsuleState();
}

class _ComicStatusCapsuleState extends State<ComicStatusCapsule> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    final now = DateTime.now();
    _timer = Timer(Duration(seconds: 60 - now.second), () {
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ink = HomePalette.of(context).eink;
    final color = ink ? Colors.black : Colors.white;
    final time = MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.now(), alwaysUse24HourFormat: true);
    return IgnorePointer(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: ink ? Colors.white : const Color(0xCD16171A),
          shape: StadiumBorder(
            side: ink ? const BorderSide() : BorderSide.none,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            '$time   ·   ${widget.page} / ${widget.count}',
            semanticsLabel: '$time，第 ${widget.page} 页，共 ${widget.count} 页',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 12,
              height: 1.25,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}
