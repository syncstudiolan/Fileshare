import 'package:flutter/material.dart';

void playFlyToSendAnimation({
  required BuildContext context,
  required GlobalKey cartKey,
  required GlobalKey sendButtonKey,
  required String label,
}) {
  final cartBox = cartKey.currentContext?.findRenderObject() as RenderBox?;
  final sendBox = sendButtonKey.currentContext?.findRenderObject() as RenderBox?;
  if (cartBox == null ||
      sendBox == null ||
      !cartBox.hasSize ||
      !sendBox.hasSize) {
    return;
  }
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  final startPos = cartBox.localToGlobal(Offset.zero);
  final startSize = cartBox.size;
  final endCenter = sendBox
      .localToGlobal(Offset(sendBox.size.width / 2, sendBox.size.height / 2));

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _FlyToSendOverlay(
      startRect: startPos & startSize,
      endCenter: endCenter,
      label: label,
      onFinished: () {
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlay.insert(entry);
}

class _FlyToSendOverlay extends StatefulWidget {
  const _FlyToSendOverlay({
    required this.startRect,
    required this.endCenter,
    required this.label,
    required this.onFinished,
  });

  final Rect startRect;
  final Offset endCenter;
  final String label;
  final VoidCallback onFinished;

  @override
  State<_FlyToSendOverlay> createState() => _FlyToSendOverlayState();
}

class _FlyToSendOverlayState extends State<_FlyToSendOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
  );
  late final Animation<double> _move = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOutBack,
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.65, 1.0, curve: Curves.easeOut),
  );

  @override
  void initState() {
    super.initState();
    _controller.forward().whenComplete(() {
      if (mounted) widget.onFinished();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final startCenter = widget.startRect.center;
    final startW = widget.startRect.width.clamp(120.0, 340.0);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = _move.value;
        final curCenter = Offset.lerp(startCenter, widget.endCenter, t)!;
        final scale = (1.0 - 0.78 * t).clamp(0.18, 1.15);
        final opacity = (1.0 - _fade.value).clamp(0.0, 1.0);
        return Positioned(
          left: curCenter.dx - (startW / 2),
          top: curCenter.dy - 26,
          width: startW,
          child: IgnorePointer(
            child: Opacity(
              opacity: opacity,
              child: Transform.scale(
                scale: scale,
                child: child,
              ),
            ),
          ),
        );
      },
      child: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(16),
        color: const Color(0xFF008C93),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.send_rounded, color: Colors.white, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
