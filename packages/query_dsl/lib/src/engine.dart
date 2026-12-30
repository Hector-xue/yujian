import 'package:ledger_core/ledger_core.dart';

import 'dsl.dart';

class QueryRow {
  final String key; // 分组键（id / 日期 / 币种）
  final String label; // 展示名
  final String currency;
  final int valueMinor;
  final int count;
  final String? topTransactionId; // max 时是那笔交易

  const QueryRow({
    required this.key,
    required this.label,
    required this.currency,
    required this.valueMinor,
    required this.count,
    this.topTransactionId,
  });

  Map<String, Object?> toJson() => {
        'key': key,
        'label': label,
        'currency': currency,
        'value_minor': valueMinor,
        'value': Money(valueMinor, currency).toDecimalString(),
        'count': count,
        if (topTransactionId != null) 'transaction_id': topTransactionId,
      };

  factory QueryRow.fromJson(Map<String, Object?> j) => QueryRow(
        key: j['key'] as String,
        label: j['label'] as String,
        currency: j['currency'] as String,
        valueMinor: (j['value_minor'] as num).toInt(),
        count: (j['count'] as num?)?.toInt() ?? 0,
        topTransactionId: j['transaction_id'] as String?,
      );
}

/// 查询结果 + 依据：模型据此组织回答，不能凭上下文报数。
class QueryResult {
  final QueryDsl query;
  final List<QueryRow> rows;
  final List<QueryRow>? compareRows;
  final List<String> evidenceTransactionIds;
  final int matchedCount;

  const QueryResult({
    required this.query,
    required this.rows,
    this.compareRows,
    required this.evidenceTransactionIds,
    required this.matchedCount,
  });

  Map<String, Object?> toJson() => {
        'query': query.toJson(),
        'rows': rows.map((r) => r.toJson()).toList(),
        if (compareRows != null) 'compare_rows': compareRows!.map((r) => r.toJson()).toList(),
        'evidence': {'transaction_ids': evidenceTransactionIds, 'matched_count': matchedCount},
      };

  /// toJson 的逆（对话历史落盘用）。
  factory QueryResult.fromJson(Map<String, Object?> j) {
    List<QueryRow> rows(Object? v) => (v as List? ?? const []).cast<Map>().map((m) => QueryRow.fromJson(m.cast<String, Object?>())).toList();
    final ev = (j['evidence'] as Map?)?.cast<String, Object?>() ?? const {};
    return QueryResult(
      query: QueryDsl.fromJson((j['query'] as Map).cast<String, Object?>()),
      rows: rows(j['rows']),
      compareRows: j['compare_rows'] == null ? null : rows(j['compare_rows']),
      evidenceTransactionIds: (ev['transaction_ids'] as List? ?? const []).cast<String>(),
      matchedCount: (ev['matched_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 一个月或一天的收支。笔数包含退款，能区分「没有记录」和「正好抵消」。
class PeriodTotals {
  int _income = 0;
  int _expense = 0;
  int _count = 0;

  int get income => _income;
  int get expense => _expense;
  int get balance => income - expense;
  int get count => _count;

  void _add(bool isIncome, int signed) {
    _count++;
    if (isIncome) {
      _income += signed;
    } else {
      _expense += signed;
    }
  }
}

/// 单个币种的统计。年度按月、月度按日，从 1 月或 1 日开始，空档保留。
class PeriodStats {
  final PeriodTotals total = PeriodTotals();
  final List<PeriodTotals> buckets;
  final List<QueryRow> expenseCategories;
  final List<QueryRow> incomeCategories;

  PeriodStats._(int length, this.expenseCategories, this.incomeCategories)
      : buckets = List.generate(length, (_) => PeriodTotals());
}

class QueryEngine {
  final Ledger ledger;
  QueryEngine(this.ledger);

  /// 月度统计与年度总结共用同一批已入账的收支。年度截至今天，月度沿用整月。
  /// 使用与普通查询相同的本地日期和退款口径，一次取数，不逐月重读流水。
  Map<String, PeriodStats> periodStats({required int year, int? month}) {
    final first = DateTime.utc(year, month ?? 1);
    final last = DateTime.utc(year, (month ?? 12) + 1, 0);
    String date(DateTime d) => d.toIso8601String().substring(0, 10);
    final today = _today();
    final end = month == null && today.compareTo(date(last)) < 0 ? today : date(last);
    if (end.compareTo(date(first)) < 0) return {};
    final range = DateRange(date(first), end);
    const query = QueryDsl(
      types: [TransactionType.income, TransactionType.expense],
      groupBy: GroupBy.category,
      limit: 1 << 30, // 分类占比必须算全，不能截成前 20 项
    );
    final items = _select(query, range);
    final expenses = _aggregate(query, items.where((i) => i.tx.type != TransactionType.income).toList());
    final incomes = _aggregate(query, items.where((i) => i.tx.type == TransactionType.income).toList());
    final result = <String, PeriodStats>{};
    for (final item in items) {
      final currency = item.tx.currency;
      final stats = result.putIfAbsent(currency, () => PeriodStats._(
        month == null ? 12 : last.day,
        expenses.where((r) => r.currency == currency).toList(),
        incomes.where((r) => r.currency == currency).toList(),
      ));
      final wall = item.tx.occurredAt.wall;
      final index = (month == null ? wall.month : wall.day) - 1;
      final isIncome = item.tx.type == TransactionType.income;
      stats.total._add(isIncome, item.signed);
      stats.buckets[index]._add(isIncome, item.signed);
    }
    return result;
  }

  QueryResult run(QueryDsl q) {
    if (q.metric == Metric.balance) return _balances(q);
    if (q.metric == Metric.forecast) return _forecast(q);
    final main = _select(q, q.timeRange);
    final rows = _aggregate(q, main);
    List<QueryRow>? cmp;
    if (q.compareTo != null) cmp = _aggregate(q, _select(q, q.compareTo));
    return QueryResult(
      query: q,
      rows: rows,
      compareRows: cmp,
      evidenceTransactionIds: main.map((e) => e.tx.id).take(200).toList(),
      matchedCount: main.length,
    );
  }

  QueryResult _balances(QueryDsl q) {
    final accounts = ledger.listAccounts();
    final rows = [
      for (final a in accounts)
        if (q.filter.accountIds.isEmpty || q.filter.accountIds.contains(a.id))
          QueryRow(key: a.id, label: a.name, currency: a.currency, valueMinor: ledger.balance(a.id).minor, count: 0),
    ];
    return QueryResult(query: q, rows: rows, evidenceTransactionIds: const [], matchedCount: rows.length);
  }

  /// 线性外推（§8）：按已过天数的日均推到期末。只做这一种，不做投资类预测。
  QueryResult _forecast(QueryDsl q) {
    final today = _today();
    final range = q.timeRange ?? _thisMonth(today);
    final spentItems = _select(QueryDsl(types: const [TransactionType.expense], timeRange: range, filter: q.filter), range);
    final incomeItems = _select(QueryDsl(types: const [TransactionType.income], timeRange: range, filter: q.filter), range);
    final cur = spentItems.isNotEmpty ? spentItems.first.tx.currency : (incomeItems.isNotEmpty ? incomeItems.first.tx.currency : 'CNY');
    final spent = spentItems.where((e) => e.tx.currency == cur).fold<int>(0, (a, b) => a + b.signed);
    final income = incomeItems.where((e) => e.tx.currency == cur).fold<int>(0, (a, b) => a + b.signed);
    final from = DateTime.parse('${range.from}T00:00:00Z');
    final to = DateTime.parse('${range.to}T00:00:00Z');
    final t = DateTime.parse('${today.compareTo(range.to) > 0 ? range.to : today}T00:00:00Z');
    final totalDays = to.difference(from).inDays + 1;
    final elapsed = (t.difference(from).inDays + 1).clamp(1, totalDays);
    final remaining = totalDays - elapsed;
    final dailyAvg = spent ~/ elapsed;
    final projected = spent + dailyAvg * remaining;
    QueryRow row(String key, String label, int v) => QueryRow(key: key, label: label, currency: cur, valueMinor: v, count: spentItems.length);
    return QueryResult(
      query: q,
      rows: [
        row('spent', '已支出（$elapsed 天）', spent),
        row('daily_avg', '日均', dailyAvg),
        row('projected', '预计到期末（还有 $remaining 天）', projected),
        row('income', '期内收入', income),
        row('projected_balance', '预计结余', income - projected),
      ],
      evidenceTransactionIds: spentItems.map((e) => e.tx.id).take(200).toList(),
      matchedCount: spentItems.length,
    );
  }

  String _today() {
    final n = ledger.now();
    final local = n.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  static DateRange _thisMonth(String today) {
    final y = int.parse(today.substring(0, 4));
    final m = int.parse(today.substring(5, 7));
    final last = DateTime.utc(y, m + 1, 0).day;
    return DateRange('${today.substring(0, 7)}-01', '${today.substring(0, 7)}-${last.toString().padLeft(2, '0')}');
  }

  /// 命中的交易 + 计入的有符号金额。退款在"支出"口径里记为负数（净支出）。
  List<({Transaction tx, int signed})> _select(QueryDsl q, DateRange? range) {
    DateTime? from;
    DateTime? to;
    if (range != null) {
      // 本地日期转 UTC 粗范围（±1 天）取数，再按交易自身的本地日期精确过滤
      from = DateTime.parse('${range.from}T00:00:00Z').subtract(const Duration(days: 1));
      to = DateTime.parse('${range.to}T00:00:00Z').add(const Duration(days: 2));
    }
    final wantRefundAsNegative = q.types.contains(TransactionType.expense) && !q.types.contains(TransactionType.refund);
    final typeSet = {...q.types, if (wantRefundAsNegative) TransactionType.refund};
    final catSet = _expandCategories(q.filter.categoryIds);
    final out = <({Transaction tx, int signed})>[];
    for (final t in ledger.listTransactions(from: from, to: to, limit: 1 << 30)) {
      if (!typeSet.contains(t.type)) continue;
      if (range != null && !range.contains(t.occurredAt.localDate)) continue;
      if (catSet != null && !catSet.contains(t.categoryId)) continue;
      if (q.filter.accountIds.isNotEmpty && !t.postings.any((p) => q.filter.accountIds.contains(p.accountId))) continue;
      if (q.filter.merchantLike != null) {
        final needle = q.filter.merchantLike!.toLowerCase();
        final hay = '${t.merchant ?? ''} ${t.description ?? ''}'.toLowerCase();
        if (!hay.contains(needle)) continue;
      }
      if (q.filter.tags.isNotEmpty && !q.filter.tags.every(t.tags.contains)) continue;
      final signed = (t.type == TransactionType.refund && wantRefundAsNegative) ? -t.amountMinor : t.amountMinor;
      out.add((tx: t, signed: signed));
    }
    return out;
  }

  Set<String>? _expandCategories(List<String> ids) {
    if (ids.isEmpty) return null;
    final all = ledger.listCategories();
    final children = <String, List<String>>{};
    for (final c in all) {
      if (c.parentId != null) children.putIfAbsent(c.parentId!, () => []).add(c.id);
    }
    final out = <String>{};
    final stack = [...ids];
    while (stack.isNotEmpty) {
      final id = stack.removeLast();
      if (out.add(id)) stack.addAll(children[id] ?? const []);
    }
    return out;
  }

  List<QueryRow> _aggregate(QueryDsl q, List<({Transaction tx, int signed})> items) {
    final groups = <String, List<({Transaction tx, int signed})>>{};
    for (final it in items) {
      final key = '${_groupKey(q.groupBy, it.tx)}|${it.tx.currency}';
      groups.putIfAbsent(key, () => []).add(it);
    }
    final rows = <QueryRow>[];
    for (final e in groups.entries) {
      final gk = e.key.substring(0, e.key.lastIndexOf('|'));
      final cur = e.key.substring(e.key.lastIndexOf('|') + 1);
      final list = e.value;
      final sum = list.fold<int>(0, (a, b) => a + b.signed);
      switch (q.metric) {
        case Metric.sum:
          rows.add(QueryRow(key: gk, label: _label(q.groupBy, gk, cur), currency: cur, valueMinor: sum, count: list.length));
        case Metric.count:
          rows.add(QueryRow(key: gk, label: _label(q.groupBy, gk, cur), currency: cur, valueMinor: list.length, count: list.length));
        case Metric.avg:
          rows.add(QueryRow(key: gk, label: _label(q.groupBy, gk, cur), currency: cur, valueMinor: list.isEmpty ? 0 : sum ~/ list.length, count: list.length));
        case Metric.max:
          final top = list.reduce((a, b) => a.signed >= b.signed ? a : b);
          rows.add(QueryRow(key: gk, label: _label(q.groupBy, gk, cur), currency: cur, valueMinor: top.signed, count: list.length, topTransactionId: top.tx.id));
        case Metric.balance:
        case Metric.forecast:
          break;
      }
    }
    rows.sort((a, b) => q.descending ? b.valueMinor.compareTo(a.valueMinor) : a.valueMinor.compareTo(b.valueMinor));
    return rows.take(q.limit).toList();
  }

  String _groupKey(GroupBy g, Transaction t) => switch (g) {
        GroupBy.none => 'all',
        GroupBy.category => t.categoryId ?? '',
        GroupBy.account => t.accountId,
        GroupBy.merchant => t.merchant ?? t.description ?? '',
        GroupBy.day => t.occurredAt.localDate,
        GroupBy.month => t.occurredAt.localDate.substring(0, 7),
        GroupBy.currency => t.currency,
      };

  String _label(GroupBy g, String key, String currency) => switch (g) {
        GroupBy.none => '合计',
        GroupBy.category => ledger.category(key)?.name ?? (key.isEmpty ? '未分类' : key),
        GroupBy.account => ledger.account(key)?.name ?? key,
        GroupBy.currency => currency,
        _ => key.isEmpty ? '(无)' : key,
      };
}
