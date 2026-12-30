import 'package:flutter/foundation.dart';
import 'package:ledger_core/ledger_core.dart';
import 'package:providers/providers.dart';
import 'package:query_dsl/query_dsl.dart';

import 'errors_zh.dart';
import 'widgets/fmt.dart';

/// 同一份本机汇总用于年度信、图表和复制。模型只能改信的正文，拿不到交易。
class AnnualReport extends ChangeNotifier {
  final int year;
  final DateTime today;
  final String currency;
  final PeriodStats stats;
  AnnualReport(this.year, this.today, this.currency, this.stats);

  PeriodTotals get total => stats.total;
  String money(int n) => fmtMoney(n, currency);
  String get period => year == today.year ? '截至 ${today.month}/${today.day}' : '全年';
  late final months = [for (var i = 0; i < 12; i++) if (stats.buckets[i].count > 0) i + 1];
  int get positiveMonths => months.where((m) => stats.buckets[m - 1].balance > 0).length;
  QueryRow? get top => stats.expenseCategories.where((r) => r.valueMinor > 0).firstOrNull;

  int? _peak(int Function(PeriodTotals) value) {
    var best = 0;
    int? month;
    for (final m in months) {
      final amount = value(stats.buckets[m - 1]);
      if (amount > best) {
        best = amount;
        month = m;
      } else if (amount == best) {
        month = null; // 并列时不单独点名
      }
    }
    return months.length > 1 ? month : null;
  }

  late final bestMonth = _peak((b) => b.balance);
  late final busiestMonth = _peak((b) => b.expense);

  String get coverage => '${months.length} 个月有记录 · ${total.count} 笔收支';

  String get highlight {
    final m = bestMonth;
    final peak = busiestMonth;
    if (m != null) return '$m 月账面结余最多，共 ${money(stats.buckets[m - 1].balance)}。';
    if (peak != null) return '$peak 月支出最多，共 ${money(stats.buckets[peak - 1].expense)}。';
    return '有收支的 ${months.length} 个月里，$positiveMonths 个月有结余。';
  }

  // 只认名称也一致的内置分类。自定义、改名的分类不套用具体场景，也不送给模型。
  String? _builtIn(QueryRow row) {
    for (final c in defaultCategories) {
      if (c.id == row.key && c.name == row.label) return c.name;
    }
    return null;
  }

  static const _moments = {
    '餐饮': '把一顿顿饭写下来，平常的日子也就有了滋味。愿你忙起来的时候，也有空坐下来好好吃饭。',
    '住房': '一个能关上门安心歇脚的地方，值得在这一页里被好好记下。愿你每次回家，都能松一口气。',
    '交通': '路途也占了生活的一部分。愿你赶路的时候一路顺利，偶尔也有时间慢慢走。',
    '旅行': '翻到这一页，或许你会想起路上见过的风景。愿下一次出发，也有让你期待的地方。',
    '教育': '留给学习的那一份，可能要过一阵子才能看出它的样子。愿你一直有好奇心，也有慢慢学的时间。',
    '医疗': '这些支出不需要拿来打分。愿接下来的日子，能多一些安稳和舒服。',
    '宠物': '照顾小生命的日常，也在这里留下了印记。愿那些相伴的时光，常常给你带来快乐。',
    '娱乐': '忙碌之外，给喜欢的事留一点时间，也值得记下来。愿你常有尽兴的时候。',
    '人情': '人和人之间的牵挂，很难用一笔钱说清。愿你在惦记别人的时候，也有人惦记你。',
    '购物': '再看这些记录，也许有件东西你今天还在用。愿你买回家的喜欢，隔了很久也依然喜欢。',
    '日用': '生活常常就藏在这些不起眼的日用品里。愿你把琐碎的事情安顿好，也给自己留一点闲。',
    '通讯': '有些话，隔得再远也能听见。愿你常常接到想念的人的电话。',
  };

  String get localLetter {
    final first = months.first;
    final last = months.last;
    final intro = total.count == 1
        ? '这一页从 $first 月的一笔记录开始。以后再翻开它，或许你还记得那天的自己。'
        : months.length == 1
            ? '翻开 $year 年的账本，${total.count} 笔收支都在 $first 月。这一小段日子，也值得单独留一页。'
            : months.length == 12
                ? '从一月到十二月，每个月都能在账本里找到你的记录。${total.count} 笔收支，把这一年平常的日子连在了一起。'
                : '从 $first 月翻到 $last 月，${months.length} 个月里留下了 ${total.count} 笔收支。把散落在日子里的这些小事放到一起，才看得见走过的路。';

    final t = total;
    final String middle;
    if (t.expense < 0) {
      middle = '这一页里，退回来的钱比花出去的多。那一笔笔退款，也都回到了它们到账的月份。';
    } else if (t.income == 0 && t.expense > 0) {
      middle = '这里记下了 ${money(t.expense)} 的支出，还没有收入记录。先看清钱去了哪里，就已经是很好的开始。';
    } else if (t.balance < 0) {
      middle = '账本里，支出比收入多了 ${money(-t.balance)}。有些日子开销会大一些，别让这一页的差额，盖过你为生活花的心思。';
    } else if (t.balance == 0) {
      middle = '这些收支刚好相抵。账本合上之前，也给认真记下它们的自己一点肯定。';
    } else if (t.expense == 0) {
      middle = '账本里有 ${money(t.income)} 的收入，净支出为零。留在纸上的只是生活的一部分，慢慢记就好。';
    } else {
      final lead = months.length == 1 ? '这个月' : '有 $positiveMonths 个月收入多过支出，合计';
      middle = '$lead结余 ${money(t.balance)}。看着这些一点点留下来的余量，你有没有想起某个一直想实现的小愿望？';
    }

    final category = top;
    final moment = category == null ? null : _moments[_builtIn(category)];
    final closing = category == null
        ? '愿接下来的日子里，你有时间做喜欢的事，也有心情好好休息。'
        : '支出最多的一类是「${category.label}」，共 ${money(category.valueMinor)}。${moment ?? '愿每一笔为生活付出的钱，都能换来一点实在的安心或欢喜。'}';
    return '$intro\n\n$middle\n\n$closing';
  }

  String _monthNote(int m) {
    final b = stats.buckets[m - 1];
    if (b.expense < 0) return '$m 月净退款';
    if (b.income == 0) return '$m 月未记收入';
    if (b.balance > 0) return '$m 月有结余';
    return b.balance == 0 ? '$m 月收支相抵' : '$m 月支出较多';
  }

  /// 只提供方向、月份、笔数和内置分类。金额、分类原文、描述和模型记忆均不拼进请求。
  String get _brief {
    final categories = <String>[
      for (final r in stats.expenseCategories.where((r) => r.valueMinor > 0).take(3))
        _builtIn(r) ?? '其他',
    ];
    final t = total;
    return [
      '$year 年，$period，$coverage。仅代表已记收支，空白月份情况未知。',
      '有记录的月份为${months.join('、')}月。其中 $positiveMonths 个月有账面结余。',
      if (months.length > 1)
        '逐月情况（只用来了解起伏）为${months.map(_monthNote).join('、')}。',
      if (t.income == 0) '未记收入，不能判断真实盈亏。',
      if (t.expense < 0) '退款超过支出，不能把退款当收入或储蓄。',
      if (t.expense == 0) '净支出为零。',
      if (t.income > 0 && t.expense > 0)
        t.balance > 0 ? '合计有结余。' : t.balance == 0 ? '合计收支相抵。' : '合计支出较多，体谅开销，不评价对错。',
      if (bestMonth != null && t.income > 0) '$bestMonth 月账面结余最多。',
      if (busiestMonth != null) '$busiestMonth 月净支出最高。',
      if (categories.isNotEmpty) '净支出较多的类别依次为${categories.join('、')}。',
    ].join('\n');
  }

  bool writing = false;
  String? error;
  String? _aiLetter;
  bool get hasAiLetter => _aiLetter != null;
  String get letter => _aiLetter ?? localLetter;

  Future<void> writeWith(ChatProvider provider) async {
    if (writing || months.isEmpty) return;
    writing = true;
    error = null;
    notifyListeners();
    try {
      final result = await provider.complete(
        system: '你是余见，给记账的朋友写一封温柔、真诚的中文年度报告。只写正文，约 220 字，三个自然段，用空行分隔。'
            '从账本里的一个具体月份或日常类别落笔，写出这一年收支的特点，最后留一个贴近这份账本的小小祝愿。'
            '至少用到提供的两个细节，记录少就只谈这一段。允许有缺口，不推测职业、家庭、消费原因或经历。'
            '不要虚构事实，不评价自律，不说教，不提投资或理财建议。不得写金额、百分比，只可引用给出的月份和笔数。'
            '不用标题、称呼、落款、Markdown 或套话。',
        user: _brief,
        timeout: const Duration(seconds: 45),
      );
      final text = result.text.replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '').trim();
      if (text.length < 24 || text.length > 900 || RegExp(r'[¥￥$%％]|[0-9零〇一二三四五六七八九十百千万亿两]\s*[元块万亿]|<think>').hasMatch(text)) {
        error = friendlyError(const FormatException('AI 的回信不完整或含有未经核对的数字，请重试。'));
        return;
      }
      _aiLetter = text;
    } catch (_) {
      error = friendlyError(const FormatException('这次没能写完，原报告已保留。请检查模型连接后重试。'));
    } finally {
      writing = false;
      notifyListeners();
    }
  }

  String get plainText => [
    '余见 · $year 年度报告（$period）',
    coverage,
    '',
    '写给这一年的你',
    letter,
    hasAiLetter ? '—— 余见 · AI 撰写' : '—— 余见',
    '',
    '收入 ${money(total.income)}　支出 ${money(total.expense)}　结余 ${money(total.balance)}',
    for (final m in months)
      '$m 月　收入 ${money(stats.buckets[m - 1].income)}　支出 ${money(stats.buckets[m - 1].expense)}　结余 ${money(stats.buckets[m - 1].balance)}',
    '',
    for (final r in stats.expenseCategories) '支出 · ${r.label}　${money(r.valueMinor)}',
    for (final r in stats.incomeCategories) '收入 · ${r.label}　${money(r.valueMinor)}',
    '退款按到账月份抵扣支出，转账与余额调整不计入收支。',
  ].join('\n');
}
