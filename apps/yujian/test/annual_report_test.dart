import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger_core/ledger_core.dart';
import 'package:ledger_core/native.dart';
import 'package:providers/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yujian/src/app_state.dart';
import 'package:yujian/src/pages/stats_page.dart';
import 'package:yujian/src/settings_store.dart';
import 'package:yujian/src/theme.dart';

class _Model extends ChatProvider {
  final pending = Completer<String>();
  final prompts = <String>[];

  @override
  String get name => 'test';
  @override
  String get model => 'test';

  @override
  Future<ChatResult> complete({required String system, required String user, bool jsonMode = false, double? temperature, Duration? timeout}) async {
    prompts.add(user);
    return ChatResult(text: await pending.future, model: model, latency: Duration.zero);
  }
}

void main() {
  late AppState app;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final db = openLedgerDatabaseInMemory();
    addTearDown(db.close);
    app = AppState(Ledger(db, clock: () => DateTime(2026, 9, 15, 12)))..bootstrap();
  });

  void entry(int month, int amount, {String category = 'food', String account = 'wechat'}) {
    final d = app.ledger.propose([DraftInput(payload: {
      'type': category == 'salary' ? 'income' : 'expense',
      'account_id': account,
      'currency': account == 'usd' ? 'USD' : 'CNY',
      'amount_minor': amount,
      'category_id': category,
      'occurred_at': '2026-${month.toString().padLeft(2, '0')}-10T10:30:00+08:00',
      'merchant': '商户甲',
      'description': '私人备注',
    })], source: Source.manual).single;
    app.ledger.commit(d.id);
  }

  test('没配 AI 也有完整报告，稀疏账本、只记开销、超支和结余各用相应文案', () {
    expect(app.annualReports(2026), isEmpty);
    entry(2, 10000);
    final first = app.annualReports(2026)['CNY']!;
    expect(first.letter, contains('2 月的一笔记录'));
    expect(first.letter, contains('还没有收入记录'));
    expect(first.letter, contains('好好吃饭'));
    expect(first.plainText, contains('支出 · 餐饮　¥100.00'));
    entry(2, 7500, category: 'salary');
    expect(app.annualReports(2026)['CNY']!.letter, contains('支出比收入多了 ¥25.00'));
    entry(5, 17500, category: 'salary');
    final r = app.annualReports(2026)['CNY']!;
    expect(r.period, '截至 9/15');
    expect(r.months, [2, 5]);
    expect(r.bestMonth, 5);
    expect(r.busiestMonth, 2);
    expect(r.positiveMonths, 1);
    expect(r.letter, contains('结余 ¥150.00'));
    expect(r.plainText, contains('5 月　收入 ¥175.00'));
    expect(app.netLog.length, 0);
  });

  testWidgets('年报使用现有模型和隐私设置，只有主动点写才有请求，消息只含摘要', (tester) async {
    await app.saveSettings(const Settings(baseUrl: 'https://model.example/v1', model: 'x'));
    await tester.pump();
    expect((app.annualProvider as MeteredProvider).purpose, 'annual_report');
    app.ledger.createCategory(id: 'private', name: '自定义分类甲', kind: CategoryKind.expense);
    entry(1, 12345678, category: 'salary');
    entry(1, 78912, category: 'private');
    entry(7, 12345);
    final r = app.annualReports(2026)['CNY']!;
    expect(app.netLog.length, 0);
    final model = _Model();
    final writing = r.writeWith(model);
    await r.writeWith(model);
    expect(model.prompts, hasLength(1));
    final input = model.prompts.single;
    expect(input, contains('1 月账面结余最多'));
    expect(input, contains('餐饮'));
    for (final word in ['商户甲', '私人备注', '自定义分类甲', '微信', 'wechat', '12345', '789', '123.45', '¥']) {
      expect(input, isNot(contains(word)));
    }
    const letter = '一月的结余给生活留了余地，七月的一餐也有它的滋味。\n\n谢谢你把这些片段留了下来。';
    model.pending.complete(letter);
    await writing;
    expect(r.plainText, contains(letter));
    expect(r.plainText, contains('¥123456.78'));
    expect(app.annualReports(2026)['CNY']!.letter, letter);
    await app.setOfflineMode(true);
    await tester.pump();
    expect(app.annualProvider, isNull);
    expect(app.annualReports(2026)['CNY']!.hasAiLetter, isFalse);
    await app.saveSettings(app.settings.copyWith(offlineMode: false, localOnly: true));
    // 保存设置会排入财富、成就重算的微任务，等它们读完测试库再由 tearDown 关库。
    await tester.pump();
    expect(app.annualProvider, isNull);
  });

  test('空回复、编造金额和端点故障均保留本机版，编辑后不串用旧回信', () async {
    entry(3, 7000);
    final report = app.annualReports(2026)['CNY']!;
    final original = report.letter;
    for (final reply in ['', '这笔不在账上的花费是 ¥8000。接下来的生活，记得好好照顾自己。', null]) {
      final model = _Model();
      final run = report.writeWith(model);
      if (reply == null) {
        model.pending.completeError(ProviderException('endpoint failed'));
      } else {
        model.pending.complete(reply);
      }
      await run;
      expect(report.letter, original);
      expect(report.error, isNotNull);
      expect(report.writing, isFalse);
    }
    final slow = _Model();
    final run = report.writeWith(slow);
    entry(6, 600);
    slow.pending.complete('三月的一餐在账本里有了自己的位置，愿你接下来也有好好吃饭的时间。');
    await run;
    expect(app.annualReports(2026)['CNY']!.hasAiLetter, isFalse);
  });

  Future<void> pump(WidgetTester tester, {bool annual = false, double width = 375}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 950);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppScope(
      state: app,
      child: MaterialApp(theme: buildTheme(), home: StatsPage(annual: annual)),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('月度入口不变，切年、切币种、点月份看当月、空年不发起生成', (tester) async {
    app.ledger.createAccount(id: 'usd', name: '美元', type: AccountType.bank, currency: 'USD');
    entry(3, 999999999);
    entry(3, 700, account: 'usd');
    await pump(tester, width: 320);
    expect(find.text('2026 年 9 月'), findsOneWidget);
    await tester.tap(find.text('年度总结'));
    await tester.pumpAndSettle();
    expect(find.text('写给这一年的你'), findsOneWidget);
    expect(find.text('用 AI 写年度报告'), findsNothing);
    await tester.fling(find.byType(ListView), const Offset(300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('2025 年还没有收支记录'), findsOneWidget);
    await tester.tap(find.byTooltip('下一年'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USD'));
    await tester.pumpAndSettle();
    expect(find.textContaining('7.00 USD'), findsWidgets);
    await tester.scrollUntilVisible(find.text('3 月'), 250);
    await tester.tap(find.text('3 月'));
    await tester.pumpAndSettle();
    expect(find.text('2026 年 3 月'), findsOneWidget);
    expect(find.text('7.00 USD'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('慢响应期间保留本机信，切换年份后不串信', (tester) async {
    entry(3, 2800);
    await app.saveSettings(const Settings(baseUrl: 'https://model.example/v1', model: 'test'));
    final model = _Model();
    app.annualProvider = model;
    await pump(tester, annual: true, width: 1080);
    expect(model.prompts, isEmpty);
    await tester.tap(find.text('用 AI 写年度报告'));
    await tester.pump();
    expect(find.text('正在写年度报告…'), findsOneWidget);
    expect(find.textContaining('好好吃饭'), findsOneWidget);
    await tester.tap(find.byTooltip('上一年'));
    await tester.pumpAndSettle();
    const letter = '翻开三月的记录，看见的是一顿饭的分量。愿你接下来的日子也有热饭可吃。';
    model.pending.complete(letter);
    await tester.pumpAndSettle();
    expect(find.text(letter), findsNothing);
    await tester.tap(find.byTooltip('下一年'));
    await tester.pumpAndSettle();
    expect(find.text(letter), findsOneWidget);
    expect(model.prompts, hasLength(1));
  });
}
