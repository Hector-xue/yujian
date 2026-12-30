import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../annual_report.dart';
import '../app_state.dart';
import '../privacy/net_log.dart';
import '../theme.dart';

/// 信纸和图表留在同一页。只有点撰写才请求模型，等待和失败时仍能读完原报告。
class AnnualCover extends StatelessWidget {
  final AnnualReport report;
  const AnnualCover({super.key, required this.report});

  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: report.plainText));
      if (context.mounted) messenger.showSnackBar(const SnackBar(content: Text('已复制年度报告，含收支金额')));
    } catch (_) {
      if (context.mounted) messenger.showSnackBar(const SnackBar(content: Text('无法复制，请检查剪贴板权限')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final provider = app.annualProvider;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final y = YujianColors.of(context);
    final ink = dark ? const Color(0xFFB8DAD1) : const Color(0xFF29574F);
    return GlassCard(
      color: dark ? const Color(0xFF202F31) : const Color(0xFFFFFBF3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CustomPaint(
          painter: _Landscape(dark),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 48),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${report.year}  年度报告', style: theme.textTheme.labelLarge?.copyWith(color: ink, letterSpacing: 2)),
              const SizedBox(height: 6),
              Text('写给这一年的你', style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, color: ink)),
              const SizedBox(height: 8),
              Text(report.period, style: theme.textTheme.bodySmall?.copyWith(color: ink)),
            ]),
          ),
        ),
        ListenableBuilder(
          listenable: report,
          builder: (context, _) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final p in report.letter.split(RegExp(r'\n+')))
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(p.trim(), style: theme.textTheme.bodyLarge?.copyWith(height: 1.72)),
                ),
              Text(report.hasAiLetter ? '—— 余见 · AI 撰写' : '—— 余见',
                  textAlign: TextAlign.end, style: theme.textTheme.labelLarge?.copyWith(color: ink)),
              const SizedBox(height: 14),
              const Divider(),
              Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (provider != null)
                  FilledButton.tonalIcon(
                    icon: report.writing
                        ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.auto_awesome_outlined, size: 18),
                    onPressed: report.writing ? null : () => report.writeWith(provider),
                    label: Text(report.writing ? '正在写年度报告…' : report.hasAiLetter ? '用 AI 重写' : '用 AI 写年度报告'),
                  ),
                TextButton.icon(
                  onPressed: () => _copy(context),
                  icon: const Icon(Icons.copy_outlined, size: 16),
                  label: const Text('复制报告'),
                ),
              ]),
              if (report.error != null)
                Text(report.error!, style: theme.textTheme.bodySmall?.copyWith(color: y.danger)),
              if (provider != null)
                Text('仅向 ${hostOf(app.settings.baseUrl)} 发送月份、笔数、收支变化和主要分类，不含金额或明细。',
                    style: theme.textTheme.bodySmall?.copyWith(color: y.muted)),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// 封面插画随主题切换晨昏，山脊给长标题留出上方的空间。
class _Landscape extends CustomPainter {
  final bool dark;
  const _Landscape(this.dark);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final sky = dark
        ? const [Color(0xFF213139), Color(0xFF4B4651)]
        : const [Color(0xFFFFFCF1), Color(0xFFFFE3BB)];
    canvas.drawRect(Offset.zero & size, Paint()..shader = LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight, colors: sky,
    ).createShader(Offset.zero & size));
    final center = Offset(w * .82, h * .58);
    final radius = math.min(w * .09, h * .19);
    for (final scale in [1.65, 1.3, 1.0]) {
      canvas.drawCircle(center, radius * scale, Paint()..color =
          (dark ? const Color(0xFFFFE4B3) : const Color(0xFFFF9B55)).withValues(alpha: scale == 1 ? .93 : .13));
    }
    final birds = Paint()
      ..style = PaintingStyle.stroke
      ..color = (dark ? Colors.white : const Color(0xFF335750)).withValues(alpha: .68)
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;
    for (final (x, y, r) in [(.72, .33, 7.0), (.78, .25, 4.5), (.89, .36, 5.0)]) {
      canvas.drawPath(Path()
        ..moveTo(w * x - r, h * y - 3)
        ..relativeQuadraticBezierTo(r * .7, 0, r, 3)
        ..relativeQuadraticBezierTo(r * .35, -4, r, -4), birds);
    }
    void hill(Path ridge, int light, int night) {
      canvas.drawPath(ridge..lineTo(w, h)..lineTo(0, h)..close(), Paint()..color = Color(dark ? night : light));
    }
    hill(Path()..moveTo(0, h * .92)..cubicTo(w * .45, h * .99, w * .72, h * .69, w, h * .57), 0xFFD0D6BB, 0xFF535F65);
    hill(Path()..moveTo(0, h * .79)..cubicTo(w * .36, h * .81, w * .57, h * 1.04, w, h * .70), 0xFF91B7A5, 0xFF365258);
    hill(Path()..moveTo(0, h * .96)..cubicTo(w * .49, h * .74, w * .77, h * 1.13, w, h * .82), 0xFF54887E, 0xFF284347);
  }

  @override
  bool shouldRepaint(_Landscape oldDelegate) => dark != oldDelegate.dark;
}
