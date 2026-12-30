import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:query_dsl/query_dsl.dart';

import '../annual_report.dart';
import '../app_state.dart';
import '../theme.dart';
import '../widgets/annual_cover.dart';
import '../widgets/category_icon.dart';
import '../widgets/fmt.dart';

/// 两个入口共用切换、按月查看和分类图。打开原来的统计入口仍直接看本月。
class StatsPage extends StatefulWidget {
  final bool annual;
  const StatsPage({super.key, this.annual = false});
  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  late bool annual = widget.annual;
  DateTime? selected;
  var currency = 'CNY';
  var trend = 'expense';
  var rank = 'expense';

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final y = YujianColors.of(context);
    final now = app.ledger.now().toLocal();
    final month = selected ?? DateTime(now.year, now.month);
    final year = month.year;
    final reports = annual ? app.annualReports(year) : const <String, AnnualReport>{};
    final monthly = annual ? const <String, PeriodStats>{} : app.engine.periodStats(year: year, month: month.month);
    final currencies = (annual ? reports.keys : monthly.keys).toList()..sort();
    final cur = currencies.contains(currency) ? currency : currencies.contains('CNY') ? 'CNY' : currencies.firstOrNull ?? 'CNY';
    final report = reports[cur];
    final stats = report?.stats ?? monthly[cur];
    final total = stats?.total ?? PeriodTotals();
    final days = DateTime(year, month.month + 1, 0).day;
    final current = year == now.year && month.month == now.month;
    final elapsed = current ? now.day : month.isBefore(now) ? days : 1;
    final categories = (rank == 'income' ? stats?.incomeCategories : stats?.expenseCategories) ?? const <QueryRow>[];
    final canAdvance = !annual || year < now.year;
    void shift(int offset) {
      if (offset > 0 && !canAdvance) return;
      setState(() => selected = annual ? DateTime(year + offset, month.month) : DateTime(year, month.month + offset));
    }

    Widget section(String title, Widget child, {Widget? trailing}) => GlassCard(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 6, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 4, height: 16, decoration: BoxDecoration(color: theme.colorScheme.primary, borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 8),
              Text(title, style: theme.textTheme.titleMedium),
            ]),
            ?trailing,
          ]),
          const SizedBox(height: 12),
          child,
        ]),
      ),
    );
    Widget seg(String value, void Function(String) set) => SegmentedButton<String>(
      segments: const [ButtonSegment(value: 'expense', label: Text('支出')), ButtonSegment(value: 'income', label: Text('收入'))],
      selected: {value},
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onSelectionChanged: (v) => set(v.first),
    );
    Widget stat(String label, int minor, Color color) => Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Column(children: [
          Text(label, style: theme.textTheme.bodySmall),
          const SizedBox(height: 3),
          FittedBox(fit: BoxFit.scaleDown, child: Text(fmtMoney(minor, cur), style: theme.textTheme.titleMedium?.copyWith(color: color))),
        ]),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: FittedBox(fit: BoxFit.scaleDown, child: Text(annual ? '$year 年' : '$year 年 ${month.month} 月')),
        actions: [
          IconButton(tooltip: annual ? '上一年' : '上个月', onPressed: () => shift(-1), icon: const Icon(Icons.chevron_left)),
          IconButton(tooltip: annual ? '下一年' : '下个月', onPressed: canAdvance ? () => shift(1) : null, icon: const Icon(Icons.chevron_right)),
        ],
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if (v.abs() >= 300) shift(v < 0 ? 1 : -1);
        },
        child: Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            key: ValueKey((annual, year, month.month, cur)),
            padding: EdgeInsets.fromLTRB(16, 4, 16, 24 + MediaQuery.paddingOf(context).bottom),
            children: [
              SegmentedButton<bool>(
                segments: const [ButtonSegment(value: false, label: Text('月度统计')), ButtonSegment(value: true, label: Text('年度总结'))],
                selected: {annual},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() {
                  annual = s.first;
                  if (annual && year > now.year) selected = DateTime(now.year, now.month);
                }),
              ),
              if (currencies.length > 1)
                Wrap(spacing: 8, children: [
                  for (final code in currencies)
                    ChoiceChip(label: Text(code), selected: cur == code, onSelected: (_) => setState(() => currency = code)),
                ]),
              const SizedBox(height: 12),
              if (annual && report == null)
                GlassCard(child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
                  child: Column(children: [
                    Icon(Icons.auto_stories_outlined, color: y.muted, size: 32),
                    const SizedBox(height: 12),
                    Text('$year 年还没有收支记录', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    Text('有了第一笔收支，这里就会有一份写给你的年度报告。', textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                  ]),
                ))
              else ...[
                if (report != null) ...[
                  AnnualCover(report: report),
                  const SizedBox(height: 12),
                ],
                section(
                  '收支总览',
                  Column(children: [
                    Row(children: [
                      stat('支出', total.expense, y.expense),
                      stat('收入', total.income, y.income),
                      stat('结余', total.balance, total.balance < 0 ? y.danger : y.balance),
                    ]),
                    const SizedBox(height: 12),
                    if (report != null)
                      Text(report.highlight, style: theme.textTheme.bodyMedium)
                    else
                      Row(children: [
                        stat('日均支出', total.expense ~/ elapsed, y.muted),
                        stat('日均收入', total.income ~/ elapsed, y.muted),
                        stat('日均结余', total.balance ~/ elapsed, y.muted),
                      ]),
                  ]),
                  trailing: report == null ? null : Text(report.coverage, style: theme.textTheme.bodySmall),
                ),
                const SizedBox(height: 12),
                if (report != null)
                  section('每月收支', _Months(report, (m) => setState(() {
                    selected = DateTime(year, m);
                    currency = cur;
                    annual = false;
                  })))
                else
                  section(
                    '每日趋势',
                    SizedBox(height: 160, child: _BarChart(
                      values: stats == null ? List<int>.filled(days, 0) : [
                        for (final b in stats.buckets) trend == 'income' ? b.income : b.expense,
                      ],
                      color: trend == 'income' ? y.income : theme.colorScheme.primary, labelColor: y.muted, today: current ? now.day : null,
                    )),
                    trailing: seg(trend, (v) => setState(() => trend = v)),
                  ),
                const SizedBox(height: 12),
                section(
                  '分类占比',
                  _Categories(categories, income: rank == 'income', annual: annual),
                  trailing: seg(rank, (v) => setState(() => rank = v)),
                ),
                if (annual)
                  Padding(padding: const EdgeInsets.all(12), child: Text('仅统计已入账的收支。退款按到账月份抵扣支出，转账和余额调整不计入。', style: theme.textTheme.bodySmall)),
              ],
            ],
          ),
        )),
      ),
    );
  }
}

class _Months extends StatelessWidget {
  final AnnualReport report;
  final ValueChanged<int> open;
  const _Months(this.report, this.open);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final y = YujianColors.of(context);
    final scale = report.stats.buckets.fold<int>(1, (n, b) => math.max(n, math.max(b.income, b.expense.abs())));
    Widget cell(String text, {int? amount, Color? color}) => Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          FittedBox(fit: BoxFit.scaleDown, child: Text(text, style: color == null
              ? theme.textTheme.bodySmall
              : theme.textTheme.bodyMedium?.copyWith(color: color, fontWeight: FontWeight.w600))),
          if (amount != null) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(value: amount.abs() / scale, minHeight: 3, color: color,
                backgroundColor: y.muted.withValues(alpha: .1), borderRadius: BorderRadius.circular(2)),
          ],
        ]),
      ),
    );
    return Column(children: [
      Row(children: [const SizedBox(width: 36), cell('支出'), cell('收入'), cell('结余'), const SizedBox(width: 16)]),
      for (final m in report.months)
        Builder(builder: (context) {
          final b = report.stats.buckets[m - 1];
          return InkWell(
            onTap: () => open(m),
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(children: [
                SizedBox(width: 36, child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('$m 月'))),
                cell(report.money(b.expense), amount: b.expense, color: b.expense < 0 ? y.income : y.expense),
                cell(report.money(b.income), amount: b.income, color: y.income),
                cell(report.money(b.balance), color: b.balance < 0 ? y.danger : y.balance),
                Icon(Icons.chevron_right, size: 16, color: y.muted),
              ]),
            ),
          );
        }),
    ]);
  }
}

class _Categories extends StatelessWidget {
  final List<QueryRow> rows;
  final bool income;
  final bool annual;
  const _Categories(this.rows, {required this.income, required this.annual});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final label = income ? '收入' : '支出';
    final positive = rows.where((r) => r.valueMinor > 0).toList();
    final refunds = rows.where((r) => r.valueMinor < 0).toList();
    final sum = positive.fold<int>(0, (a, r) => a + r.valueMinor);
    if (positive.isEmpty && refunds.isEmpty) {
      final empty = rows.isEmpty ? '${annual ? '这一年' : '这个月'}还没有$label' : '支出与退款已抵消';
      return Padding(padding: const EdgeInsets.symmetric(vertical: 24), child: Center(child: Text(empty, style: theme.textTheme.bodySmall)));
    }
    final categories = {for (final c in app.categories) c.id: c};
    return Column(children: [
      if (positive.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: SizedBox.square(
            dimension: 150,
            child: Stack(alignment: Alignment.center, children: [
              CustomPaint(size: const Size.square(150), painter: _DonutPainter(
                values: positive.map((r) => r.valueMinor).toList(),
                colors: positive.map((r) => CategoryIcon.tint(r.key)).toList(),
              )),
              SizedBox(width: 102, child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(refunds.isEmpty ? label : '支出分类合计', style: theme.textTheme.bodySmall),
                FittedBox(fit: BoxFit.scaleDown, child: Text(fmtMoney(sum, positive.first.currency), style: theme.textTheme.titleMedium)),
              ])),
            ]),
          ),
        ),
      if (refunds.isNotEmpty)
        Text('净退款单独列出，不计入占比，已从总支出扣除。', style: theme.textTheme.bodySmall),
      for (final x in [...positive, ...refunds])
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            CategoryIcon(category: categories[x.key], size: 32),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, children: [
                  Text(x.valueMinor < 0 ? '${x.label} · 净退款' : x.label),
                  Text.rich(TextSpan(
                    text: fmtMoney(x.valueMinor, x.currency),
                    style: theme.textTheme.titleMedium,
                    children: [
                      if (x.valueMinor > 0) TextSpan(text: '  ${(100 * x.valueMinor / sum).toStringAsFixed(0)}%', style: theme.textTheme.bodySmall),
                    ],
                  )),
                ]),
                if (x.valueMinor > 0) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(value: x.valueMinor / positive.first.valueMinor, minHeight: 5,
                      borderRadius: BorderRadius.circular(3), color: CategoryIcon.tint(x.key).withValues(alpha: 0.9),
                      backgroundColor: theme.colorScheme.outlineVariant.withValues(alpha: 0.5)),
                ],
              ]),
            ),
          ]),
        ),
    ]);
  }
}

/// 每日柱状图：一天一根，今天高亮，横轴标 1/6/11/16/21/26。
class _BarChart extends StatelessWidget {
  final List<int> values;
  final Color color;
  final Color labelColor;
  final int? today;
  const _BarChart({required this.values, required this.color, required this.labelColor, this.today});
  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.infinite, painter: _BarPainter(values: values, color: color, labelColor: labelColor, today: today));
}

class _BarPainter extends CustomPainter {
  final List<int> values;
  final Color color;
  final Color labelColor;
  final int? today;
  _BarPainter({required this.values, required this.color, required this.labelColor, this.today});

  @override
  void paint(Canvas canvas, Size size) {
    const bottom = 18.0;
    final h = size.height - bottom;
    final maxV = values.fold<int>(0, math.max);
    final n = values.length;
    final slot = size.width / n;
    final barW = math.max(2.0, slot * 0.55);
    final bg = Paint()..color = labelColor.withValues(alpha: 0.12);
    final fg = Paint()..color = color;
    final hi = Paint()..color = color.withValues(alpha: 0.35);
    for (var i = 0; i < n; i++) {
      final x = i * slot + (slot - barW) / 2;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, 0, barW, h), const Radius.circular(2)), bg);
      if (maxV > 0 && values[i] > 0) {
        final bh = math.max(3.0, h * values[i] / maxV);
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, h - bh, barW, bh), const Radius.circular(2)), fg);
      }
      if (today != null && today == i + 1) canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x - 1, 0, barW + 2, h), const Radius.circular(3)), hi..style = PaintingStyle.stroke);
    }
    final tp = TextPainter(textDirection: TextDirection.ltr);
    for (var d = 1; d <= n; d += 5) {
      tp.text = TextSpan(text: '$d', style: TextStyle(fontSize: 10, color: labelColor));
      tp.layout();
      tp.paint(canvas, Offset((d - 1) * slot + slot / 2 - tp.width / 2, h + 4));
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) => old.values != values || old.color != color || old.today != today;
}

class _DonutPainter extends CustomPainter {
  final List<int> values;
  final List<Color> colors;
  _DonutPainter({required this.values, required this.colors});
  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<int>(0, (a, b) => a + b);
    if (total == 0) return;
    final rect = Rect.fromLTWH(10, 10, size.width - 20, size.height - 20);
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = 2 * math.pi * values[i] / total;
      canvas.drawArc(rect, start, sweep - math.min(sweep * .15, .02), false, Paint()..color = colors[i].withValues(alpha: 0.95)..style = PaintingStyle.stroke..strokeWidth = 18..strokeCap = StrokeCap.butt);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) => old.values != values;
}
