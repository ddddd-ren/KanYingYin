import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/theme/app_theme.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';

/// 预览仅绘制示例片库，不读取用户的媒体或海报。
class ThemeModePicker extends StatelessWidget {
  const ThemeModePicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final ThemeMode value;
  final ValueChanged<ThemeMode>? onChanged;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxWidth <
          MediaQuery.textScalerOf(context).scale(14) * 15;
      final items = [
        for (final mode in ThemeMode.values) _option(context, mode, compact),
      ];
      if (compact) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: items,
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: constraints.maxWidth < 520 ? 4 : 16,
        children: [for (final item in items) Expanded(child: item)],
      );
    });
  }

  Widget _option(BuildContext context, ThemeMode mode, bool compact) {
    final scheme = Theme.of(context).colorScheme;
    final selected = value == mode;
    final preview = AspectRatio(
      aspectRatio: 16 / 9,
      child: AnimatedContainer(
        duration: AppMotion.duration(context, AppMotion.change),
        curve: AppMotion.curve,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(8)),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            width: selected ? 2 : 1,
            color: selected ? scheme.primary : scheme.outlineVariant,
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(painter: _LibraryPreview(mode)),
            if (selected)
              Positioned(
                right: 6,
                top: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(Icons.check_rounded,
                        size: 16, color: scheme.onPrimary),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final label = Text(
      switch (mode) {
        ThemeMode.system => '跟随系统',
        ThemeMode.light => '浅色',
        ThemeMode.dark => '深色',
      },
      textAlign: compact ? TextAlign.start : TextAlign.center,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: selected ? scheme.primary : scheme.onSurface,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
    );
    return Semantics(
      checked: selected,
      inMutuallyExclusiveGroup: true,
      child: TextButton(
        key: ValueKey('theme-mode-${mode.name}'),
        onPressed: onChanged == null ? null : () => onChanged!(mode),
        style: DesktopControls.buttonStyle(context, active: selected).copyWith(
          padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        ),
        child: compact
            ? Row(
                children: [
                  SizedBox(width: 88, child: preview),
                  const SizedBox(width: 12),
                  Expanded(child: label),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [preview, const SizedBox(height: 10), label],
              ),
      ),
    );
  }
}

class _LibraryPreview extends CustomPainter {
  const _LibraryPreview(this.mode);

  final ThemeMode mode;
  static const _skies = [
    (Color(0xFF80C9FF), Color(0xFF423781)),
    (Color(0xFFA286D6), Color(0xFFFF925E)),
    (Color(0xFF045FB4), Color(0xFFFFCC71)),
    (Color(0xFF283566), Color(0xFFBC85BA)),
    (Color(0xFFF7BE87), Color(0xFFC35053)),
    (Color(0xFF9CD3BF), Color(0xFF276962)),
    (Color(0xFF4365A7), Color(0xFF17283F)),
    (Color(0xFF789CF3), Color(0xFF954E83)),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 240, size.height / 135);
    _surface(canvas, dark: mode == ThemeMode.dark);
    if (mode == ThemeMode.system) {
      canvas.save();
      canvas.clipPath(Path()
        ..moveTo(174, 0)
        ..lineTo(240, 0)
        ..lineTo(240, 135)
        ..lineTo(66, 135)
        ..close());
      _surface(canvas, dark: true);
      canvas.restore();
    }
    for (var i = 0; i < _skies.length; i++) {
      final (start, end) = _skies[i];
      final rect = Rect.fromLTWH(62.0 + i % 4 * 43, 22.0 + i ~/ 4 * 54, 35, 47);
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)));
      canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [start, end],
          ).createShader(rect),
      );
      canvas.translate(rect.left, rect.top);
      canvas.drawCircle(Offset(i.isEven ? 23 : 11, 12 + (i % 3) * 3.0),
          i % 3 == 0 ? 5 : 7, Paint()..color = const Color(0xBFFFF2CC));
      final peak = i.isEven ? 12.0 : 23.0;
      canvas.drawPath(
        Path()
          ..moveTo(0, 35)
          ..lineTo(peak, 16 + i * 1.6)
          ..lineTo(35, 36)
          ..lineTo(35, 47)
          ..lineTo(0, 47)
          ..close(),
        Paint()..color = const Color(0x750D2440),
      );
      canvas.drawPath(
        Path()
          ..moveTo(0, 30 + i * 1.2)
          ..quadraticBezierTo(18, 45, 35, 28 + i * 1.3)
          ..lineTo(35, 47)
          ..lineTo(0, 47)
          ..close(),
        Paint()..color = const Color(0xBF12233D),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  void _surface(Canvas canvas, {required bool dark}) {
    final paint = Paint();
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 240, 135),
      paint..color = dark ? AppTheme.darkBackground : AppTheme.lightBackground,
    );
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 50, 135),
      paint
        ..color = dark ? AppTheme.darkRaisedSurface : const Color(0xFFE5EBF2),
    );
    for (var i = 0; i < 7; i++) {
      final y = 13 + i * 17.0;
      paint.color = i == 0
          ? (dark ? AppTheme.brandBlue : AppTheme.lightBrandBlue)
          : (dark ? Colors.white30 : Colors.black26);
      canvas.drawCircle(Offset(11, y), i == 0 ? 4 : 3, paint);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(19, y - 1.5, i % 3 == 0 ? 17 : 22, 3),
          const Radius.circular(1.5),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_LibraryPreview oldDelegate) => mode != oldDelegate.mode;
}
