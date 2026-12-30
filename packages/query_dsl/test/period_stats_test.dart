import 'package:ledger_core/ledger_core.dart';
import 'package:ledger_core/native.dart';
import 'package:query_dsl/query_dsl.dart';
import 'package:test/test.dart';

void main() {
  late Ledger ledger;
  late QueryEngine engine;
  setUp(() {
    final db = openLedgerDatabaseInMemory();
    addTearDown(db.close);
    ledger = Ledger(db, clock: () => DateTime(2026, 9, 15, 12))..seedDefaultCategories();
    for (final id in ['cash', 'bank', 'usd']) {
      ledger.createAccount(id: id, name: id, type: AccountType.bank, currency: id == 'usd' ? 'USD' : 'CNY');
    }
    engine = QueryEngine(ledger);
  });

  Transaction add(String at, int amount, {String type = 'expense', String category = 'food', String? refund, String account = 'cash'}) {
    final draft = ledger.propose([DraftInput(payload: {
      'type': type,
      'occurred_at': at,
      'account_id': account,
      'currency': account == 'usd' ? 'USD' : 'CNY',
      'amount_minor': amount,
      if (type == 'income' || type == 'expense') 'category_id': category,
      if (refund != null) 'refund_of_id': refund,
      if (type == 'transfer') 'to_account_id': 'bank',
      if (type == 'adjustment') ...{'description': '校准', 'metadata': {'direction': 'increase'}},
    })], source: Source.manual).single;
    return ledger.commit(draft.id);
  }

  test('按记录时的本地年月分组，跨年退款抵扣当年支出，分币种且漏记月份不补造', () {
    final prior = add('2024-12-31T23:50:00-08:00', 60000, category: 'shopping');
    add('2025-01-01T00:10:00+08:00', 120000, type: 'income', category: 'salary');
    add('2025-02-12T03:01:00Z', 30000, type: 'refund', refund: prior.id);
    add('2025-12-31T23:59:59-08:00', 25000);
    add('2026-01-01T00:00:00+08:00', 500);
    add('2025-03-15T11:00:00Z', 1999, account: 'usd');
    add('2025-03-16T11:00:00Z', 1000, type: 'transfer');
    add('2025-03-17T11:00:00Z', 1000, type: 'adjustment');
    final voided = add('2025-04-09T00:00:00Z', 600);
    ledger.commit(ledger.propose([DraftInput(kind: DraftKind.void_, targetTransactionId: voided.id, payload: {'reason': '误填'})], source: Source.manual).single.id);
    ledger.propose([DraftInput(payload: voided.toPayload())], source: Source.manual);
    final r = engine.periodStats(year: 2025);
    expect(r['USD']!.total.expense, 1999);
    final c = r['CNY']!;
    expect(c.total.count, 3);
    expect(c.total.income, 120000);
    expect(c.total.expense, -5000);
    expect(c.total.balance, 125000);
    expect(c.buckets.length, 12);
    expect(c.buckets[0].income, 120000);
    expect(c.buckets[1].expense, -30000);
    expect(c.buckets[2].count, 0);
    expect(c.buckets[11].expense, 25000);
    expect(c.expenseCategories.map((e) => e.valueMinor), [25000, -30000]);
    final monthly = [for (var m = 1; m <= 12; m++) engine.periodStats(year: 2025, month: m)['CNY']?.total.balance ?? 0];
    expect(monthly.reduce((a, b) => a + b), c.total.balance);
    expect(engine.periodStats(year: 2024)['CNY']!.total.expense, 60000);
    expect(engine.periodStats(year: 2026)['CNY']!.total.expense, 500);
  });

  test('当年只算到今天，收支抵消仍有记录，保留闰日', () {
    expect(engine.periodStats(year: 2026), isEmpty);
    final expense = add('2026-09-15T11:00:00Z', 200);
    add('2026-09-15T11:30:00Z', 200, type: 'refund', refund: expense.id);
    add('2026-09-16T00:00:00+14:00', 1234);
    add('2024-02-29T01:00:00+13:00', 321);
    final c = engine.periodStats(year: 2026)['CNY']!;
    expect(c.total.count, 2);
    expect(c.total.expense, 0);
    expect(c.buckets[8].count, 2);
    expect(engine.periodStats(year: 2027), isEmpty);
    final feb = engine.periodStats(year: 2024, month: 2)['CNY']!;
    expect(feb.buckets.length, 29);
    expect(feb.buckets.last.expense, 321);
  });

  test('全年和分类合计不受默认查询条数与分类数量限制', () {
    for (var i = 0; i < 55; i++) {
      ledger.createCategory(id: 'cat$i', name: '分类$i', kind: CategoryKind.expense);
      add('2025-01-01T12:00:00Z', 100 + i, category: 'cat$i');
    }
    final s = engine.periodStats(year: 2025)['CNY']!;
    expect(s.expenseCategories.length, 55);
    expect(s.total.expense, 6985);
    expect(s.expenseCategories.fold<int>(0, (sum, c) => sum + c.valueMinor), s.total.expense);
  });
}
