import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Intent;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:interpreter/interpreter.dart' show SetupAnswerKind, SetupChoice, SetupOutcome, SetupQuestion, answerSetupQuestion, answerSetupReady, applySetupChoice, nextSetupQuestion;
import 'package:ledger_core/ledger_core.dart';
import 'package:persona/persona.dart';
import 'package:providers/providers.dart';
import 'package:query_dsl/query_dsl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_state.dart';
import '../privacy/net_log.dart';
import '../theme.dart';
import '../version.dart';
import '../voice/chat_files_native.dart' if (dart.library.js_interop) '../voice/chat_files_web.dart';
import '../voice/local_asr_native.dart' if (dart.library.js_interop) '../voice/local_asr_web.dart';
import '../voice/offline_asr_sheet.dart';
import '../voice/speech_output.dart';
import '../voice/voice_input.dart';
import '../widgets/draft_card.dart';
import '../widgets/fmt.dart';
import '../widgets/manual_entry_sheet.dart';
import '../widgets/persona_avatar.dart';
import '../widgets/setup_card.dart';
import 'ai_page.dart';
import 'budgets_page.dart';
import 'calendar_page.dart';
import 'goals_page.dart';
import 'stats_page.dart';
import '../errors_zh.dart';

sealed class _Msg {
  Map<String, Object?> toJson();

  /// 历史里认不出的条目丢掉（比如以后加的类型），别让整段历史读不出来。
  static _Msg? fromJson(Map<String, Object?> j) => switch (j['t']) {
        'user' => _UserMsg(j['text'] as String),
        'text' => _TextMsg(j['text'] as String, meta: j['meta'] as String?),
        'draft' => _DraftMsg(j['group'] as String, (j['meta'] as String?) ?? ''),
        'query' => _QueryMsg(QueryResult.fromJson((j['result'] as Map).cast<String, Object?>()), (j['meta'] as String?) ?? ''),
        'sticker' => _StickerMsg(j['text'] as String),
        'image' => _ImageMsg(name: (j['name'] as String?) ?? '', path: j['path'] as String?),
        'goal' => _GoalMsg(name: (j['name'] as String?) ?? '', amountMinor: (j['amount'] as num?)?.toInt() ?? 0, goalId: j['goal_id'] as String?),
        'setup' => _SetupMsg.fromJson(j),
        _ => null,
      };
}

class _UserMsg extends _Msg {
  final String text;
  _UserMsg(this.text);
  @override
  Map<String, Object?> toJson() => {'t': 'user', 'text': text};
}

class _DraftMsg extends _Msg {
  final String groupId;
  final String meta;
  _DraftMsg(this.groupId, this.meta);
  @override
  Map<String, Object?> toJson() => {'t': 'draft', 'group': groupId, 'meta': meta};
}

class _QueryMsg extends _Msg {
  final QueryResult result;
  final String meta;
  _QueryMsg(this.result, this.meta);
  @override
  Map<String, Object?> toJson() => {'t': 'query', 'result': result.toJson(), 'meta': meta};
}

class _TextMsg extends _Msg {
  final String text;
  /// 气泡下的小字：哪个模型在陪聊（让人知道配的模型真在用）。
  final String? meta;
  _TextMsg(this.text, {this.meta});
  @override
  Map<String, Object?> toJson() => {'t': 'text', 'text': text, if (meta != null) 'meta': meta};
}

/// 用户发的图片：bytes 只在本次会话里有，path 落盘后历史里再读。
class _ImageMsg extends _Msg {
  final String name;
  final String? path;
  Uint8List? bytes;
  _ImageMsg({required this.name, this.path, this.bytes});
  @override
  Map<String, Object?> toJson() => {'t': 'image', 'name': name, 'path': path};
}

/// 人格甩出来的表情包（大 emoji）。
/// 对话里识别出的「攒 X 买 Y」：一张「建这个目标」卡；建好后记住 goalId，点开跳目标页。
class _GoalMsg extends _Msg {
  final String name;
  final int amountMinor;
  String? goalId;
  _GoalMsg({required this.name, required this.amountMinor, this.goalId});
  @override
  Map<String, Object?> toJson() => {'t': 'goal', 'name': name, 'amount': amountMinor, if (goalId != null) 'goal_id': goalId};
}

/// 对话建档卡片：说了负债 / 资产 → 一张「我理解的是……」卡，缺的一项项问，确认才建，建好能撤销。
/// 整张卡（待建的项、问到哪、建出来的 id）都存在对话历史里，退出 App 再回来接着问 / 还能撤销。
class _SetupMsg extends _Msg {
  final List<SetupItem> items;
  SetupCardStatus status;
  List<SetupApplied> applied;
  final String meta;
  String? note;
  _SetupMsg({required this.items, required this.status, required this.meta, this.applied = const [], this.note});

  @override
  Map<String, Object?> toJson() => {
        't': 'setup',
        'items': [for (final i in items) i.toJson()],
        'status': status.name,
        if (applied.isNotEmpty) 'applied': [for (final a in applied) a.toJson()],
        'meta': meta,
        if (note != null) 'note': note,
      };

  static _SetupMsg? fromJson(Map<String, Object?> j) {
    try {
      return _SetupMsg(
        items: [for (final i in (j['items'] as List)) SetupItem.fromJson((i as Map).cast<String, Object?>())],
        status: SetupCardStatus.values.asNameMap()[j['status']] ?? SetupCardStatus.paused,
        applied: [for (final a in (j['applied'] as List?) ?? const []) SetupApplied.fromJson((a as Map).cast<String, Object?>())],
        meta: (j['meta'] as String?) ?? '',
        note: j['note'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

class _StickerMsg extends _Msg {
  final String text;
  _StickerMsg(this.text);
  @override
  Map<String, Object?> toJson() => {'t': 'sticker', 'text': text};
}

/// 对话页：说一句话 → 草稿卡（确认后落账）/ 查询结果。
class ChatPage extends StatefulWidget {
  const ChatPage({super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _msgs = <_Msg>[];
  var _busy = false;
  final _voice = VoiceInput();
  var _phase = VoicePhase.idle;
  var _historyLoaded = false;
  var _voiceMode = false; // 输入栏：键盘 / 按住说话
  var _holding = false;
  var _cancelHint = false; // 手指上滑到取消区
  final _tts = SpeechOutput();
  var _speak = false;
  var _stickerCount = 0;
  /// 点了「登记负债 / 资产」：下一句按建档理解（不猜是不是在记账）。
  var _setupMode = false;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    // 游戏层的人格化消息（成就 / 升级 / 任务结算 / 发薪日 / 月末复盘）从这里进对话
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _game = AppScope.of(context).game..addListener(_drainGameMessages);
      _drainGameMessages();
    });
  }

  Listenable? _game;

  void _drainGameMessages() {
    if (!mounted || !_historyLoaded) return;
    final app = AppScope.of(context);
    final msgs = app.game.takeMessages();
    if (msgs.isEmpty) return;
    setState(() {
      for (final m in msgs) {
        _msgs.add(_TextMsg(m.text, meta: m.meta));
        if (m.sticker != null) _msgs.add(_StickerMsg(m.sticker!));
      }
    });
    _saveHistory();
    _jumpToEnd();
  }

  @override
  void dispose() {
    if (_saveTimer != null) unawaited(_writeHistory()); // 还有没落盘的，走之前写掉
    _game?.removeListener(_drainGameMessages);
    _voice.dispose();
    _tts.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------- 历史落盘
  static const _historyKey = 'chat_history_v1';
  static const _historyMax = 200;

  Future<void> _loadHistory() async {
    try {
      final p = await SharedPreferences.getInstance();
      _voiceMode = p.getBool('chat_voice_mode') ?? false;
      _speak = p.getBool('chat_speak') ?? false;
      _stickerCount = p.getInt('chat_sticker_n') ?? 0;
      final raw = p.getString(_historyKey);
      if (raw != null && raw.isNotEmpty) {
        final list = (jsonDecode(raw) as List).cast<Map>().map((m) => _Msg.fromJson(m.cast<String, Object?>())).whereType<_Msg>().toList();
        // 上次没问完的建档卡：放下，要点「继续」才接着问（别让隔天随口一句「好」把它确认了）
        for (final m in list) {
          if (m is _SetupMsg && (m.status == SetupCardStatus.asking || m.status == SetupCardStatus.ready)) m.status = SetupCardStatus.paused;
        }
        if (mounted) setState(() => _msgs.addAll(list));
      }
    } catch (_) {
      // 历史坏了就从空开始，不影响记账
    }
    if (mounted) setState(() => _historyLoaded = true);
    _jumpToEnd(animate: false);
    _drainGameMessages();
    _maybeGreet();
  }

  // 落盘合并：一轮对话会连着改好几次消息（用户一句、解析卡、回复、成就消息…），每次都把最多 200 条整体序列化写一遍太费；
  // 0.8 秒内的合成一次，离开页面时立刻写掉。
  Timer? _saveTimer;

  Future<void> _saveHistory() async {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () => unawaited(_writeHistory()));
  }

  Future<void> _writeHistory() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    try {
      final p = await SharedPreferences.getInstance();
      final keep = _msgs.length > _historyMax ? _msgs.sublist(_msgs.length - _historyMax) : _msgs;
      await p.setString(_historyKey, jsonEncode(keep.map((m) => m.toJson()).toList()));
      await p.setInt(_lastMsgKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  // ------------------------------------------------------------- 陪聊
  static const _lastMsgKey = 'chat_last_msg_ms';
  static const _greetGap = Duration(hours: 6);

  /// 隔了半天再打开：它先开口（像个真会惦记你的角色），而不是一片空白等你说。只在有模型时。
  Future<void> _maybeGreet() async {
    if (!mounted) return;
    final app = AppScope.of(context);
    final c = app.companion;
    if (c == null || _busy) return;
    try {
      final p = await SharedPreferences.getInstance();
      final last = p.getInt(_lastMsgKey) ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - last < _greetGap.inMilliseconds) return;
      await p.setInt(_lastMsgKey, DateTime.now().millisecondsSinceEpoch); // 先占位，别因为慢或失败而反复问候
      final r = await c.chat(user: '', history: _recentTurns(), memory: app.memory.lines, ledgerBrief: app.ledgerBrief(), assistantName: app.settings.assistantName);
      if (!mounted) return;
      setState(() {
        _msgs.add(_TextMsg(r.text, meta: _chatMeta(r.model)));
        if (r.sticker != null) _msgs.add(_StickerMsg(r.sticker!));
      });
      _say(r.text);
      _saveHistory();
      _jumpToEnd();
    } catch (_) {
      // 问候失败就安静，别在对话里报错
    }
  }

  static String _chatMeta(String? model) => '${model ?? '模型'} · 陪聊';

  /// 最近几轮给模型当上下文（只要用户和它说的话，卡片不算）。
  List<ChatTurn> _recentTurns({int max = 12}) {
    final out = <ChatTurn>[];
    for (final m in _msgs.reversed) {
      if (m is _UserMsg) out.add(ChatTurn.user(m.text));
      if (m is _TextMsg && !m.text.startsWith('（记住了')) out.add(ChatTurn.assistant(m.text));
      if (out.length >= max) break;
    }
    return out.reversed.toList();
  }

  /// 解析器说这句不是记账也不是查询：交给陪聊层。没模型就直说去配。
  Future<void> _companionReply(AppState app, String text) async {
    final c = app.companion;
    if (c == null) {
      setState(() {
        _busy = false;
        _msgs.add(_TextMsg('${app.replier.template(PersonaEvent.notUnderstood)}\n${app.settings.offlineMode ? '现在是纯本地模式，陪聊关着（聊天要把话发给模型）。想聊的话到「更多 → 隐私」关掉纯本地模式。' : '想让我陪你聊天的话，先在「更多 → 模型与语音」配一个模型。'}'));
      });
      _saveHistory();
      _jumpToEnd();
      return;
    }
    CompanionReply r;
    try {
      r = await c.chat(user: app.settings.redact ? redactForModel(text) : text, history: _recentTurns().where((t) => !(t.fromUser && t.text == text)).toList(), memory: app.memory.lines, ledgerBrief: app.ledgerBrief(), assistantName: app.settings.assistantName);
    } on ProviderException catch (e) {
      r = CompanionReply(text: '${app.replier.template(PersonaEvent.modelUnavailable)}（${e.message}）');
    } catch (e) {
      r = CompanionReply(text: '${app.replier.template(PersonaEvent.modelUnavailable)}（${friendlyError(e)}）');
    }
    if (!mounted) return;
    final learned = await app.memory.addAll(r.remember);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _msgs.add(_TextMsg(r.text, meta: r.model == null ? null : _chatMeta(r.model)));
      if (r.sticker != null) _msgs.add(_StickerMsg(r.sticker!));
      if (learned.isNotEmpty) _msgs.add(_TextMsg('（记住了：${learned.join('；')}）', meta: '可在「人格与角色 → 它记住的事」里管理'));
    });
    _say(r.text);
    _saveHistory();
    _jumpToEnd();
  }

  Future<void> _clearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('清空对话？'),
        content: const Text('只清掉这里的聊天记录，账本不动。'),
        actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('清空'))],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _msgs.clear());
    await _writeHistory();
  }

  void _jumpToEnd({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final end = _scroll.position.maxScrollExtent;
      animate ? _scroll.animateTo(end, duration: const Duration(milliseconds: 200), curve: Curves.easeOut) : _scroll.jumpTo(end);
    });
  }

  // ------------------------------------------------------------- 名字
  Future<void> _renameAssistant() async {
    final app = AppScope.of(context);
    final ctl = TextEditingController(text: app.settings.assistantName ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('给它起个名字'),
        content: TextField(controller: ctl, autofocus: true, decoration: InputDecoration(hintText: app.persona.name, helperText: '留空就用人格名'), onSubmitted: (x) => Navigator.pop(d, x)),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')), FilledButton(onPressed: () => Navigator.pop(d, ctl.text), child: const Text('保存'))],
      ),
    );
    if (v == null || !mounted) return;
    await app.saveSettings(app.settings.copyWith(assistantName: v.trim().isEmpty ? '' : v.trim()));
  }

  // ------------------------------------------------------------- 语音
  static const _micPermissionText = '没有麦克风权限。系统设置 → 应用 → 余见 → 权限 里打开麦克风；小米 / HyperOS 提示「未知来源应用」的话，先在应用信息页右上角 ⋮ →「允许受限设置」。';

  /// 提示只出一次，别每按一下就刷一行；权限类的顺手给「打开应用设置」。
  void _notice(String text) {
    if (!mounted) return;
    final last = _msgs.isEmpty ? null : _msgs.last;
    if (last is! _TextMsg || last.text != text) {
      setState(() => _msgs.add(_TextMsg(text)));
      _saveHistory();
    }
    if (text == _micPermissionText && !kIsWeb) {
      final app = AppScope.of(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('麦克风权限没开'), action: SnackBarAction(label: '打开应用设置', onPressed: () => app.notifications.openAppInfo())));
    }
  }

  Future<void> _toggleVoice() async {
    final app = AppScope.of(context);
    if (_phase == VoicePhase.transcribing) return;
    if (_phase != VoicePhase.idle) {
      try {
        final text = await _voice.stop(onPhase: _setPhase);
        if (text != null) _voiceFinal(text);
      } catch (e) {
        _setPhase(VoicePhase.idle);
        _notice('识别出错：${friendlyError(e)}');
      }
      return;
    }
    if (!await _voice.hasPermission()) {
      _notice(_micPermissionText);
      return;
    }
    // 云转写：用用户配的模型端点 + 转写模型名
    final cfg = app.settings.providerConfig;
    final tm = app.settings.effectiveTranscribeModel;
    // 录音出网也要进出网记录（多大的录音、去了哪、成没成）
    _voice.transcriber = cfg != null && tm != null && tm.isNotEmpty
        ? (bytes, name, mime) => app.netLog.track(() => transcribeAudio(cfg, bytes, filename: name, mime: mime, model: tm), kind: 'transcribe', purpose: 'asr', host: hostOf(cfg.baseUrl), model: tm, bytes: bytes.length)
        : null;
    try {
      await _voice.start(
        onPartial: (t) {
          _input.text = t;
          _input.selection = TextSelection.collapsed(offset: t.length);
        },
        onFinal: _voiceFinal,
        onPhase: _setPhase,
        onNotice: _notice,
        onFailed: _voiceFailed,
      );
    } on VoiceUnavailable catch (e) {
      _voiceFailed(e.reason);
    }
  }

  /// 几条路都不通：聊天里写一次原因，SnackBar 每次都弹（别让人以为按钮坏了），能装离线包就直接给按钮。
  void _voiceFailed(String reason) {
    final canOffline = LocalAsr.supported;
    _notice(canOffline ? '这台手机的系统语音识别不能用（$reason）。装一个离线语音包（约 ${LocalAsr.approxMb} MB，下载一次）就不再依赖系统；或者在「模型与语音 → 语音」里填「云端转写」走云端。长按麦克风看诊断。' : '语音识别都没走通：$reason。长按麦克风看诊断。');
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        content: Text(canOffline ? '系统语音不可用。装离线语音包（${LocalAsr.approxMb} MB）就能用' : '语音识别没走通，长按麦克风看诊断'),
        action: canOffline
            ? SnackBarAction(label: '下载离线包', onPressed: _installOffline)
            : SnackBarAction(label: '去配置', onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AiPage()))),
      ));
  }

  /// 下载离线语音包（带进度），装完直接开始听。
  Future<void> _installOffline() async {
    if (!mounted) return;
    final ok = await showOfflineAsrDownload(context);
    if (ok && mounted) {
      _voice.broken.clear();
      await _toggleVoice();
    }
  }

  Future<void> _voiceDiagnostics() async {
    final app = AppScope.of(context);
    final r = _voice.lastReport;
    final cloud = app.settings.transcribeModel;
    final offline = await LocalAsr.installed();
    if (!mounted) return;
    String line(String k, String label) => '$label：${r[k] ?? (k == 'cloud' ? (cloud == null || cloud.isEmpty ? '没配「语音转写模型」' : '已配 $cloud，还没用到') : '还没试过')}';
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('语音诊断'),
        content: SingleChildScrollView(
            child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('麦克风权限：${_voice.broken.isEmpty && r.isEmpty ? '未检查' : '已检查'}', style: Theme.of(d).textTheme.bodySmall),
            const SizedBox(height: 8),
            Text('⓪ 离线识别：${r['local'] ?? (offline ? '已安装，还没用到' : '未安装（约 ${LocalAsr.approxMb} MB）')}'),
            const SizedBox(height: 6),
            Text('① ${line('system', '系统语音识别')}'),
            const SizedBox(height: 6),
            Text('② ${line('intent', '系统语音弹窗')}'),
            const SizedBox(height: 6),
            Text('③ ${line('cloud', '云端转写')}'),
            const SizedBox(height: 10),
            Text('⓪ 装了就优先走，完全不依赖手机系统；①② 由手机系统提供，小米 / HyperOS 等常常不可用；③ 模型端点支持 /audio/transcriptions 就能用。', style: Theme.of(d).textTheme.bodySmall),
            if (_voice.log.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('最近日志', style: Theme.of(d).textTheme.bodySmall),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 140),
                child: SingleChildScrollView(child: Text(_voice.log.reversed.take(12).join('\n'), style: Theme.of(d).textTheme.bodySmall?.copyWith(fontSize: 11))),
              ),
            ],
          ],
        )),
        actions: [
          TextButton(
              onPressed: () {
                final text = ['余见 $appVersion 语音诊断', '离线包：${offline ? '已装' : '未装'}', ...r.entries.map((e) => '${e.key}: ${e.value}'), '--- 日志 ---', ..._voice.log].join('\n');
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('诊断信息已复制，发给开发者')));
              },
              child: const Text('复制日志')),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('关闭')),
          if (LocalAsr.supported && !offline)
            FilledButton(
                onPressed: () {
                  Navigator.pop(d);
                  _installOffline();
                },
                child: const Text('下载离线语音包')),
          TextButton(
              onPressed: () {
                Navigator.pop(d);
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AiPage()));
              },
              child: const Text('去设置')),
        ],
      ),
    );
  }

  void _setPhase(VoicePhase p) {
    if (mounted) setState(() => _phase = p);
  }

  // 按住说话（微信式）：按下开始，松开就发，上滑取消
  // 引擎起来要几百毫秒（首次还有权限弹窗），手指可能在这之前就松开：记下来，起来后立刻收尾，别让录音悬着
  var _releasedWhileStarting = false;
  var _releasedAsCancel = false;
  var _holdStartedMs = 0;

  Future<void> _holdStart() async {
    if (_busy || _phase != VoicePhase.idle) return;
    setState(() {
      _holding = true;
      _cancelHint = false;
      _releasedWhileStarting = false;
      _releasedAsCancel = false;
    });
    _holdStartedMs = DateTime.now().millisecondsSinceEpoch;
    await _toggleVoice(); // idle → 开始听 / 录音
    if (!mounted) return;
    if (_phase == VoicePhase.idle) {
      setState(() => _holding = false); // 没开始成（会有提示）
      return;
    }
    if (_releasedWhileStarting) {
      _releasedWhileStarting = false;
      setState(() => _holding = false);
      // 按了不到半秒就松开：多半是误触，当取消；否则照常停止并发送
      final tooShort = DateTime.now().millisecondsSinceEpoch - _holdStartedMs < 500;
      if (_releasedAsCancel || tooShort) {
        await _voice.cancel(onPhase: _setPhase);
        _input.clear();
      } else {
        await _toggleVoice();
      }
    }
  }

  Future<void> _holdEnd({required bool cancel}) async {
    if (!_holding) return;
    final reallyCancel = cancel || _cancelHint;
    if (_phase == VoicePhase.idle) {
      // 引擎还没起来：留给 _holdStart 收尾
      _releasedWhileStarting = true;
      _releasedAsCancel = reallyCancel;
      setState(() => _cancelHint = false);
      return;
    }
    setState(() {
      _holding = false;
      _cancelHint = false;
    });
    if (reallyCancel) {
      await _voice.cancel(onPhase: _setPhase);
      _input.clear();
      return;
    }
    await _toggleVoice(); // listening/recording → 停止并发送
  }

  void _voiceFinal(String text) {
    if (!mounted) return;
    final t = text.trim();
    if (t.isEmpty) {
      _notice('没听清，再说一遍');
      return;
    }
    _input.text = t;
    _send();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    final app = AppScope.of(context);
    // 正在追问：这句先当成回答；答不上就把追问放下（卡片留着能「继续」），这句照常处理
    final active = _activeSetup;
    if (active != null && _answerSetup(app, active, text)) {
      _input.clear();
      return;
    }
    final explicit = _setupMode;
    setState(() {
      _msgs.add(_UserMsg(text));
      _busy = true;
      _setupMode = false;
      _input.clear();
    });
    // 像在说自己的负债 / 资产（「欠白条 5000，每月 15 号还 1000」「工行定期 1 万」）：出建档卡，不进记账
    SetupOutcome? so;
    try {
      so = await app.trySetup(text, explicit: explicit);
    } catch (_) {
      so = null; // 建档解析出错不影响记账
    }
    if (!mounted) return;
    if (so != null && so.items.isNotEmpty) {
      _startSetup(app, so);
      return;
    }
    if (explicit) {
      setState(() {
        _busy = false;
        _msgs.add(_TextMsg('没看出是哪笔欠款或存款。可以这样说：\n「欠白条 5000，每月 15 号还 1000」\n「房贷还剩 30 万，每月还 4500」\n「工行定期 1 万，明年 3 月到期」\n「小李欠我 3000」'));
      });
      _saveHistory();
      _jumpToEnd();
      return;
    }
    final r = await app.say(text);
    if (!mounted) return;
    if (r.error == null && r.query == null && r.drafts.isEmpty) {
      // 不是账、不是问账：陪聊
      await _companionReply(app, text);
      return;
    }
    final noModel = r.result.notes.any((n) => n.contains('no model configured'));
    final meta = r.result.modelUsed != null
        ? '规则 + ${r.result.modelUsed}'
        : noModel
            ? '规则解析 · 未配置模型'
            : r.result.degraded
                ? '规则解析 · 模型暂时不可用'
                : '规则解析';
    // 人格只拿到事件摘要，拿不到账本
    String reply;
    if (r.error != null) {
      reply = r.error!;
    } else if (r.query != null) {
      final rows = r.query!.rows;
      final label = rows.isEmpty ? '这段时间没有匹配的记录' : '${rows.first.label} ${fmtMoney(rows.first.valueMinor, rows.first.currency)}${rows.length > 1 ? ' 等 ${rows.length} 项' : ''}';
      reply = await app.replier.reply(PersonaEvent.queryAnswered, n: rows.length, label: label);
    } else if (r.drafts.isNotEmpty) {
      final missing = r.drafts.expand((d) => d.missingFields).toSet();
      reply = missing.isNotEmpty
          ? await app.replier.reply(PersonaEvent.missingFields, n: r.drafts.length, label: missing.map(_fieldName).join('、'))
          : await app.replier.reply(PersonaEvent.draftsProposed, n: r.drafts.length);
      if (r.result.degraded && !noModel) reply = '${app.replier.template(PersonaEvent.modelUnavailable)} $reply';
    } else {
      reply = await app.replier.reply(PersonaEvent.notUnderstood);
    }
    if (!mounted) return;
    final stickerEvent = r.query != null ? PersonaEvent.queryAnswered : null;
    setState(() {
      _busy = false;
      if (r.query != null) {
        _msgs.add(_QueryMsg(r.query!, meta));
      } else if (r.drafts.isNotEmpty) {
        _msgs.add(_DraftMsg(r.drafts.first.groupId, meta));
      }
      // 人格回复是空的（极简助手：记账卡片本身已经说清楚了）就不再加一句「1 笔待确认」
      if (reply.trim().isNotEmpty) _msgs.add(_TextMsg(reply));
      final sug = app.game.takeSuggestion();
      if (sug != null) _msgs.add(_GoalMsg(name: sug.name, amountMinor: sug.amountMinor));
      if (stickerEvent != null) _maybeSticker(app, stickerEvent);
    });
    _say(reply);
    _saveHistory();
    _jumpToEnd();
  }

  // ------------------------------------------------------------- 对话建档

  /// 正在追问 / 等确认的那张卡（只认最新的一张建档卡）。
  _SetupMsg? get _activeSetup {
    for (final m in _msgs.reversed) {
      if (m is _SetupMsg) return m.status == SetupCardStatus.asking || m.status == SetupCardStatus.ready ? m : null;
    }
    return null;
  }

  static String _setupMeta(SetupOutcome so) => so.modelUsed != null
      ? '规则 + ${so.modelUsed} · 确认后才会建'
      : so.notes.any((n) => n.startsWith('model unavailable') || n.startsWith('model error'))
          ? '规则解析 · 模型暂时不可用 · 确认后才会建'
          : '规则解析 · 确认后才会建';

  void _startSetup(AppState app, SetupOutcome so) {
    final env = app.setupEnv();
    // 之前没问完的卡先放下
    for (final m in _msgs) {
      if (m is _SetupMsg && (m.status == SetupCardStatus.asking || m.status == SetupCardStatus.ready)) m.status = SetupCardStatus.paused;
    }
    final allExisting = so.items.every((i) => i.existingAccountId != null);
    final q = allExisting ? null : nextSetupQuestion(so.items, env);
    final m = _SetupMsg(items: so.items, status: allExisting ? SetupCardStatus.info : (q == null ? SetupCardStatus.ready : SetupCardStatus.asking), meta: _setupMeta(so));
    setState(() {
      _busy = false;
      _msgs.add(m);
    });
    if (q != null) _say(q.text);
    _saveHistory();
    _jumpToEnd();
  }

  /// 打字回答追问。返回 true = 这句被追问吃掉了。
  bool _answerSetup(AppState app, _SetupMsg m, String text) {
    final env = app.setupEnv();
    final q = nextSetupQuestion(m.items, env);
    final kind = q == null ? answerSetupReady(text) : answerSetupQuestion(m.items, q, text, env);
    switch (kind) {
      case SetupAnswerKind.notAnswer:
        setState(() => m.status = SetupCardStatus.paused);
        return false;
      case SetupAnswerKind.cancel:
        setState(() {
          _msgs.add(_UserMsg(text));
          m.status = SetupCardStatus.cancelled;
          _msgs.add(_TextMsg('好，不建了。'));
        });
        _saveHistory();
        _jumpToEnd();
        return true;
      case SetupAnswerKind.confirm:
        setState(() => _msgs.add(_UserMsg(text)));
        _confirmSetup(app, m);
        return true;
      case SetupAnswerKind.requiredSkip:
        setState(() {
          _msgs.add(_UserMsg(text));
          _msgs.add(_TextMsg('这一项不填建不了。说个大概的数也行，或者说「算了」。'));
        });
        _saveHistory();
        _jumpToEnd();
        return true;
      case SetupAnswerKind.answered:
        _advanceSetup(app, m, question: q!.text, answer: text);
        return true;
    }
  }

  void _chooseSetup(AppState app, _SetupMsg m, SetupQuestion q, SetupChoice c) {
    if (m != _activeSetup) return;
    final it = m.items[q.itemIndex];
    if (!applySetupChoice(it, q.slot, c, app.setupEnv())) return;
    _advanceSetup(app, m, question: q.text, answer: c.label);
  }

  /// 答了一问：问题和回答留在对话里，卡片挪到最后，接着问下一项（或等确认）。
  void _advanceSetup(AppState app, _SetupMsg m, {required String question, required String answer}) {
    final next = nextSetupQuestion(m.items, app.setupEnv());
    setState(() {
      _msgs.remove(m);
      _msgs.add(_TextMsg(question));
      _msgs.add(_UserMsg(answer));
      m.status = next == null ? SetupCardStatus.ready : SetupCardStatus.asking;
      m.note = null;
      _msgs.add(m);
    });
    _say(next?.text ?? '都齐了，看一眼没问题就点「确认建立」。');
    _saveHistory();
    _jumpToEnd();
  }

  void _confirmSetup(AppState app, _SetupMsg m) {
    if (m.status == SetupCardStatus.applied) return; // 连点 / 重复确认：只建一次
    try {
      final r = app.applySetup(m.items);
      setState(() {
        m.applied = r;
        m.status = SetupCardStatus.applied;
        m.note = null;
        _msgs.remove(m);
        _msgs.add(m);
      });
    } on Exception catch (e) {
      setState(() => m.note = friendlyError(e));
    }
    _saveHistory();
    _jumpToEnd();
  }

  void _undoSetup(AppState app, _SetupMsg m) {
    if (m.status != SetupCardStatus.applied) return;
    try {
      final deleted = app.undoSetup(m.applied);
      final archived = m.applied.length - deleted;
      setState(() {
        m.status = SetupCardStatus.undone;
        m.note = archived > 0 ? '有 $archived 个账户上已经有记录了，只归档没删（账户页「已归档」里能恢复）' : null;
      });
    } on Exception catch (e) {
      setState(() => m.note = friendlyError(e));
    }
    _saveHistory();
  }

  void _resumeSetup(AppState app, _SetupMsg m) {
    final q = nextSetupQuestion(m.items, app.setupEnv());
    setState(() {
      for (final x in _msgs) {
        if (x is _SetupMsg && x != m && (x.status == SetupCardStatus.asking || x.status == SetupCardStatus.ready)) x.status = SetupCardStatus.paused;
      }
      m.status = q == null ? SetupCardStatus.ready : SetupCardStatus.asking;
      _msgs.remove(m);
      _msgs.add(m);
    });
    if (q != null) _say(q.text);
    _saveHistory();
    _jumpToEnd();
  }

  Future<void> _editSetup(AppState app, _SetupMsg m, int i) async {
    final changed = await showSetupItemEditSheet(context, m.items[i], app.setupEnv());
    if (!changed || !mounted) return;
    final q = nextSetupQuestion(m.items, app.setupEnv());
    setState(() {
      m.note = null;
      if (m.status != SetupCardStatus.paused) m.status = q == null ? SetupCardStatus.ready : SetupCardStatus.asking;
    });
    _saveHistory();
  }

  void _toggleSetupMode() {
    setState(() {
      _setupMode = !_setupMode;
      if (_setupMode) _msgs.add(_TextMsg('说说你现在的欠款或存款，比如「欠白条 5000，每月 15 号还 1000」「工行定期 1 万」。一句话里说几件都行，我整理成一张卡给你确认。'));
    });
    _saveHistory();
    _jumpToEnd();
  }

  /// 人格偶尔甩一个表情包（在 setState 里调用）。
  void _maybeSticker(AppState app, PersonaEvent event) {
    final st = app.persona.sticker(event, _stickerCount++);
    if (st != null) _msgs.add(_StickerMsg(st));
    SharedPreferences.getInstance().then((p) => p.setInt('chat_sticker_n', _stickerCount));
  }

  /// 朗读回复（用户开了才读）：配了语音合成模型走云端真人感语音，否则系统 TTS；都没有就静默。
  Future<void> _say(String text) async {
    if (!_speak || !mounted || text.trim().isEmpty) return;
    final app = AppScope.of(context);
    await _tts.speak(text, app.settings, meter: app.usage, log: app.netLog);
  }

  /// 单条朗读：不看全局开关。
  Future<void> _speakOnce(String text) async {
    if (!mounted) return;
    final app = AppScope.of(context);
    await _tts.speak(text, app.settings, meter: app.usage, log: app.netLog);
  }

  Future<void> _toggleSpeak() async {
    setState(() => _speak = !_speak);
    if (!_speak) await _tts.stop();
    final p = await SharedPreferences.getInstance();
    await p.setBool('chat_speak', _speak);
  }

  Future<void> _toggleVoiceMode() async {
    setState(() => _voiceMode = !_voiceMode);
    final p = await SharedPreferences.getInstance();
    await p.setBool('chat_voice_mode', _voiceMode);
  }

  static String _fieldName(String f) => switch (f) {
        'account_id' => '账户',
        'to_account_id' => '转入账户',
        'category_id' => '分类',
        'amount_minor' => '金额',
        'occurred_at' => '时间',
        'refund_of_id' => '原交易',
        _ => f,
      };

  Future<void> _pickImage() async {
    final app = AppScope.of(context);
    // 没有视觉模型（纯本地模式 / 没配）：Android 走本机 OCR + 规则（图不出手机）；别的平台没本机识别，直接指路，别先开相册再报错
    final local = app.vision == null;
    if (local && !app.screenshots.supported) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(app.settings.offlineMode ? '纯本地模式下不把图片发给模型，这个平台也没有本机识别' : '识别截图需要先配置模型'),
          action: SnackBarAction(label: '去配置', onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AiPage()))),
        ));
      return;
    }
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 85);
    if (x == null || !mounted) return;
    final bytes = await x.readAsBytes();
    final path = await saveChatImage(bytes, x.name.split('.').last.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '').ifEmpty('jpg'));
    if (!mounted) return;
    setState(() {
      _msgs.add(_ImageMsg(name: x.name, path: path, bytes: bytes));
      _busy = true;
    });
    final r = local ? (await app.sayImageLocally(x.path)) ?? await app.sayImage(bytes, x.mimeType ?? 'image/jpeg') : await app.sayImage(bytes, x.mimeType ?? 'image/jpeg');
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (r.error != null) {
        _msgs.add(_TextMsg(r.error!));
      } else {
        _msgs.add(_DraftMsg(r.drafts.first.groupId, '截图识别 · ${r.modelUsed}'));
      }
    });
    if (r.error == null) {
      final reply = await app.replier.reply(PersonaEvent.draftsProposed, n: r.drafts.length);
      if (mounted && reply.trim().isNotEmpty) setState(() => _msgs.add(_TextMsg(reply)));
    }
    _saveHistory();
    _jumpToEnd();
  }

  Future<void> _afterCommit(int n) async {
    final app = AppScope.of(context);
    final reply = await app.replier.reply(PersonaEvent.recorded, n: n);
    if (!mounted) return;
    setState(() {
      _msgs.add(_TextMsg(reply));
      _maybeSticker(app, PersonaEvent.recorded);
    });
    _say(reply);
    _saveHistory();
    _jumpToEnd();
  }

  Future<void> _consumeShare(AppState app) async {
    final item = app.takeShare();
    if (item == null) return;
    if (item.kind == 'text' && (item.text ?? '').trim().isNotEmpty) {
      _input.text = item.text!.trim();
      await _send();
    } else if (item.kind == 'image' && item.bytes != null) {
      final path = await saveChatImage(item.bytes!, (item.mime ?? 'image/jpeg').contains('png') ? 'png' : 'jpg');
      if (!mounted) return;
      setState(() {
        _msgs.add(_ImageMsg(name: '分享的图片', path: path, bytes: item.bytes));
        _busy = true;
      });
      final r = await app.sayImage(item.bytes!, item.mime ?? 'image/jpeg');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _msgs.add(r.error != null ? _TextMsg(r.error!) : _DraftMsg(r.drafts.first.groupId, '截图识别 · ${r.modelUsed}'));
      });
    }
    _saveHistory();
    _jumpToEnd();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    if (app.pendingShare != null && !_busy) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _consumeShare(app));
    }
    return Scaffold(
      // 标题栏透明、列表伸到它下面：滚上去的消息在标题栏下沿慢慢淡出，不再被一刀切断（和底部输入框一样）
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: theme.colorScheme.surface.withValues(alpha: 0), // 别用 Colors.transparent（透明黑，切主题会闪灰）
        surfaceTintColor: theme.colorScheme.surface.withValues(alpha: 0),
        title: InkWell(
          onTap: _renameAssistant,
          borderRadius: BorderRadius.circular(8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            PersonaAvatar(app.persona, size: 36),
            const SizedBox(width: 10),
            Text(app.settings.assistantName ?? app.persona.name),
            const SizedBox(width: 6),
            Icon(Icons.edit_outlined, size: 14, color: theme.textTheme.bodySmall?.color)
          ]),
        ),
        actions: [if (_msgs.isNotEmpty) IconButton(tooltip: '清空对话', onPressed: _clearHistory, icon: const Icon(Icons.delete_sweep_outlined))],
      ),
      // 聊天列表铺满到底；输入框浮在上面，列表在输入框上方渐隐（不再被一排快捷按钮 + 输入框一刀切断）。
      // 快捷功能收进输入框左边的「＋」面板：底部从三层（快捷按钮 / 输入框 / 底栏）变两层
      body: LayoutBuilder(builder: (context, box) {
        final bottomPad = MediaQuery.paddingOf(context).bottom; // 底栏 + 系统手势条（Shell 加进来的）
        final topPad = MediaQuery.paddingOf(context).top; // 状态栏 + 标题栏（extendBodyBehindAppBar 时 Scaffold 加进来的）
        final inputTop = bottomPad + _inputH; // 输入框顶边离 body 底边多远
        final h = box.maxHeight <= 0 ? 1.0 : box.maxHeight;
        // 底部渐隐带：输入框顶边往上 32 开始变淡，到顶边往下 8 完全透明（输入框和底栏后面不留字）
        final fadeEnd = ((h - inputTop + 8) / h).clamp(0.0, 1.0);
        final fadeStart = ((h - inputTop - 32) / h).clamp(0.0, fadeEnd);
        // 顶部渐隐带：标题栏下沿往上 6 完全透明，往下 28 才完全显出来（标题后面不留字）
        final topClear = ((topPad - 6) / h).clamp(0.0, fadeStart);
        final topSolid = ((topPad + 28) / h).clamp(topClear, fadeStart);
        return Stack(children: [
          Positioned.fill(
            child: _msgs.isEmpty && _historyLoaded
                ? Padding(
                    padding: EdgeInsets.only(top: topPad, bottom: inputTop),
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            PersonaAvatar(app.persona, size: 96),
                            const SizedBox(height: 16),
                            Text('${app.replier.template(PersonaEvent.greeting)}\n\n"午饭花了 28"\n"昨天打车 36，微信付的"\n"这个月餐饮花了多少"\n"欠白条 5000，每月 15 号还 1000"${app.companion != null ? '\n也可以随便聊聊，它记得你说过的事' : '\n配上模型后还能陪你聊天'}\n\n识别截图、手动记一笔、登记负债都在输入框左边的「＋」里',
                                textAlign: TextAlign.center, style: theme.textTheme.bodyMedium?.copyWith(color: theme.textTheme.bodySmall?.color, height: 1.8)),
                          ],
                        ),
                      ),
                    ),
                  )
                : ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (r) => LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: const [Color(0x00FFFFFF), Color(0x00FFFFFF), Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00FFFFFF)],
                      stops: [0, topClear, topSolid, fadeStart, fadeEnd],
                    ).createShader(r),
                    child: ListView.builder(
                      controller: _scroll,
                      // 底下留出输入框 + 底栏的高度：滚到底时最后一条完整露在输入框上面
                      padding: EdgeInsets.fromLTRB(16, topPad + 12, 16, inputTop + 12),
                      itemCount: _msgs.length,
                      itemBuilder: (ctx, i) => Padding(padding: const EdgeInsets.only(bottom: 12), child: _buildMsg(_msgs[i], app, theme)),
                    ),
                  ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: _MeasureHeight(
                onHeight: (v) {
                  if (mounted && (v - _inputH).abs() > 0.5) setState(() => _inputH = v);
                },
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                  child: Row(
                    children: [
                      if (VoiceInput.platformSupported)
                        GestureDetector(
                          onLongPress: _voiceDiagnostics,
                          child: IconButton(
                            onPressed: _busy || _phase != VoicePhase.idle ? null : _toggleVoiceMode,
                            icon: Icon(_voiceMode ? Icons.keyboard_alt_outlined : Icons.mic_none),
                            tooltip: _voiceMode ? '切到键盘' : '切到语音（长按看诊断）',
                          ),
                        ),
                      IconButton(
                        onPressed: _busy ? null : _openTools,
                        tooltip: '更多功能',
                        // 登记模式开着时「＋」用强调色，提醒下一句按登记理解
                        icon: Icon(Icons.add_circle_outline, color: _setupMode ? theme.colorScheme.primary : null),
                      ),
                      Expanded(
                        child: _voiceMode
                            ? _HoldToTalk(
                                phase: _phase,
                                holding: _holding,
                                cancel: _cancelHint,
                                partial: _input.text,
                                onStart: _holdStart,
                                onEnd: (cancel) => _holdEnd(cancel: cancel),
                                onMove: (up) {
                                  if (up != _cancelHint) setState(() => _cancelHint = up);
                                },
                              )
                            : TextField(
                                controller: _input,
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) => _send(),
                                decoration: InputDecoration(
                                  hintText: switch (_phase) {
                                    VoicePhase.idle => _setupMode ? '说说欠款或存款…' : '记一笔，或问问账本',
                                    VoicePhase.listening => '在听…',
                                    VoicePhase.recording => '录音中…',
                                    VoicePhase.transcribing => '转写中…',
                                  },
                                ),
                              ),
                      ),
                      const SizedBox(width: 6),
                      if (!_voiceMode)
                        IconButton.filled(
                            onPressed: _busy ? null : _send, icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.arrow_upward)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ]);
      }),
    );
  }

  /// 输入区的实际高度（字号、语音按钮都会影响）：列表底部留白和渐隐带按它算。
  double _inputH = 64;

  /// 「＋」面板：以前横排在输入框上面的快捷功能。点了先关面板再做。
  Future<void> _openTools() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final y = YujianColors.of(ctx);
        Widget tile(String id, IconData icon, String label, {bool enabled = true, bool on = false}) => InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: enabled ? () => Navigator.pop(ctx, id) : null,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: on ? theme.colorScheme.primary.withValues(alpha: 0.14) : y.solidFill,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: on ? theme.colorScheme.primary : y.cardBorder, width: on ? 1.2 : 0.6),
                  ),
                  child: Icon(icon, size: 24, color: enabled ? theme.colorScheme.primary : y.muted),
                ),
                const SizedBox(height: 6),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: enabled ? theme.colorScheme.onSurface : y.muted)),
              ]),
            );
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 4,
            mainAxisSpacing: 4,
            crossAxisSpacing: 8,
            childAspectRatio: 1.0,
            children: [
              tile('shot', Icons.image_outlined, '识别截图', enabled: !_busy),
              tile('manual', Icons.edit_note, '手动记一笔'),
              tile('setup', Icons.account_balance_outlined, _setupMode ? '取消登记' : '登记负债 / 资产', on: _setupMode),
              tile('stats', Icons.bar_chart, '本月统计'),
              tile('calendar', Icons.calendar_month_outlined, '日历'),
              tile('budgets', Icons.savings_outlined, '预算'),
              tile('speak', _speak ? Icons.volume_up : Icons.volume_off_outlined, _speak ? '朗读：开' : '朗读：关', on: _speak),
              tile('annual', Icons.auto_stories_outlined, '年度总结'),
            ],
          ),
        );
      },
    );
    if (!mounted || picked == null) return;
    final nav = Navigator.of(context);
    switch (picked) {
      case 'shot':
        await _pickImage();
      case 'manual':
        await showManualEntrySheet(context);
      case 'setup':
        _toggleSetupMode();
      case 'stats':
        await nav.push(MaterialPageRoute<void>(builder: (_) => const StatsPage()));
      case 'annual':
        await nav.push(MaterialPageRoute<void>(builder: (_) => const StatsPage(annual: true)));
      case 'calendar':
        await nav.push(MaterialPageRoute<void>(builder: (_) => const CalendarPage()));
      case 'budgets':
        await nav.push(MaterialPageRoute<void>(builder: (_) => const BudgetsPage()));
      case 'speak':
        await _toggleSpeak();
    }
  }

  Widget _buildMsg(_Msg m, AppState app, ThemeData theme) {
    final y = YujianColors.of(context);
    Widget withAvatar(Widget child) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PersonaAvatar(app.persona, size: 42),
            const SizedBox(width: 10),
            Expanded(child: child),
          ],
        );
    switch (m) {
      case _UserMsg():
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 300),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                borderRadius: const BorderRadius.only(topLeft: Radius.circular(18), topRight: Radius.circular(18), bottomLeft: Radius.circular(18), bottomRight: Radius.circular(6))),
            child: Text(m.text, style: TextStyle(color: theme.colorScheme.onPrimary, fontSize: 15, height: 1.4)),
          ),
        );
      case _TextMsg():
        return withAvatar(Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 300),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                        color: y.solidFill,
                        borderRadius: const BorderRadius.only(topLeft: Radius.circular(6), topRight: Radius.circular(18), bottomLeft: Radius.circular(18), bottomRight: Radius.circular(18)),
                        border: Border.all(color: y.cardBorder, width: 0.6)),
                    child: Text(m.text, style: theme.textTheme.bodyMedium?.copyWith(fontSize: 15)),
                  ),
                ),
                // 点一下听它说（不用开全局朗读）
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _speakOnce(m.text),
                  child: Padding(padding: const EdgeInsets.fromLTRB(4, 6, 2, 6), child: Icon(Icons.volume_up_outlined, size: 16, color: y.muted)),
                ),
              ],
            ),
            if (m.meta != null) Padding(padding: const EdgeInsets.only(top: 3, left: 4), child: Text(m.meta!, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11))),
          ],
        ));
      case _ImageMsg():
        return Align(
          alignment: Alignment.centerRight,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220, maxHeight: 280),
              child: _ChatImage(msg: m),
            ),
          ),
        );
      case _StickerMsg():
        return withAvatar(Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(m.text, style: const TextStyle(fontSize: 44, height: 1.1)))));
      case _DraftMsg():
        final drafts = app.ledger.listDrafts(groupId: m.groupId);
        if (drafts.isEmpty) return withAvatar(Text('（这组草稿已处理）· ${m.meta}', style: theme.textTheme.bodySmall));
        return withAvatar(Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DraftGroupCard(drafts: drafts, onChanged: () => setState(() {}), onCommitted: _afterCommit),
            Padding(padding: const EdgeInsets.only(top: 4, left: 4), child: Text(m.meta, style: theme.textTheme.bodySmall)),
          ],
        ));
      case _QueryMsg():
        return withAvatar(_QueryCard(result: m.result, meta: m.meta));
      case _SetupMsg():
        final env = app.setupEnv();
        final active = identical(m, _activeSetup);
        final q = active ? nextSetupQuestion(m.items, env) : null;
        return withAvatar(SetupCard(
          items: m.items,
          env: env,
          status: m.status,
          question: q,
          note: m.note,
          meta: m.meta,
          existingNames: {for (final i in m.items) if (i.existingAccountId != null) i.existingAccountId!: app.accountName(i.existingAccountId)},
          onChoice: q == null || _busy ? null : (c) => _chooseSetup(app, m, q, c),
          onConfirm: () => _confirmSetup(app, m),
          onCancel: () {
            setState(() => m.status = SetupCardStatus.cancelled);
            _saveHistory();
          },
          onUndo: () => _undoSetup(app, m),
          onResume: () => _resumeSetup(app, m),
          onEdit: (i) => _editSetup(app, m, i),
        ));
      case _GoalMsg():
        return withAvatar(GlassCard(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('🎯 ${m.name} · ${fmtMoney(m.amountMinor, 'CNY')}', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(m.goalId == null ? '建成目标后，存进去的钱会从「可花的」里划走，攒够了从这里花出去。' : '已经建好了。', style: theme.textTheme.bodySmall),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: m.goalId == null
                    ? FilledButton.tonal(
                        onPressed: () async {
                          final g = await app.game.createGoal(kind: GoalKind.wish, name: m.name, targetMinor: m.amountMinor, emoji: '🎯');
                          if (!mounted) return;
                          setState(() => m.goalId = g.id);
                          _saveHistory();
                        },
                        child: const Text('建这个目标'))
                    : TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GoalsPage())), child: const Text('去目标页')),
              ),
            ]),
          ),
        ));
    }
  }
}

/// 聊天里的图片：本次会话有 bytes 直接画，否则从落盘路径读；都没有就画个占位。
class _ChatImage extends StatelessWidget {
  final _ImageMsg msg;
  const _ChatImage({required this.msg});
  @override
  Widget build(BuildContext context) {
    final y = YujianColors.of(context);
    Widget placeholder() => Container(width: 160, height: 90, alignment: Alignment.center, color: y.cardFill, child: Text('［图片 ${msg.name}］', style: Theme.of(context).textTheme.bodySmall));
    if (msg.bytes != null) return Image.memory(msg.bytes!, fit: BoxFit.cover);
    if (msg.path == null) return placeholder();
    return FutureBuilder<Uint8List?>(
      future: readChatImage(msg.path!),
      builder: (ctx, snap) {
        final b = snap.data;
        if (b == null) return placeholder();
        msg.bytes = b;
        return Image.memory(b, fit: BoxFit.cover);
      },
    );
  }
}

/// 按住说话的大按钮。按住 / 松开 / 上滑取消 / 识别中的状态全在这一个按钮里，系统识别有片段就把片段显示在按钮上，输入区不另加状态条。
class _HoldToTalk extends StatelessWidget {
  final VoicePhase phase;
  final bool holding;
  final bool cancel;
  final String partial;
  final VoidCallback onStart;
  final void Function(bool cancel) onEnd;
  final void Function(bool up) onMove;
  const _HoldToTalk({required this.phase, required this.holding, required this.cancel, required this.partial, required this.onStart, required this.onEnd, required this.onMove});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final y = YujianColors.of(context);
    final active = holding && phase != VoicePhase.idle;
    final label = switch (phase) {
      VoicePhase.transcribing => '识别中…',
      _ when !active => '按住 说话',
      _ when cancel => '松开 取消',
      _ when partial.isNotEmpty => partial,
      _ => '松开 发送 · 上滑取消',
    };
    final tint = cancel ? y.danger : theme.colorScheme.primary;
    return GestureDetector(
      onLongPressStart: (_) => onStart(),
      onLongPressMoveUpdate: (d) => onMove(d.localOffsetFromOrigin.dy < -70),
      onLongPressEnd: (_) => onEnd(false),
      // 手势被系统打断（弹窗、来电、布局跳动）不当取消，按松开处理，别把用户说的一段话扔了
      onLongPressCancel: () => onEnd(false),
      onTap: () => ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('按住说话，松开发送，上滑取消'), duration: Duration(seconds: 2))),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: cancel ? y.danger.withValues(alpha: 0.14) : active ? theme.colorScheme.primary.withValues(alpha: 0.18) : y.solidFill,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: active ? tint : y.cardBorder, width: active ? 1.4 : 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (phase == VoicePhase.transcribing)
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(cancel ? Icons.delete_outline : active ? Icons.graphic_eq : Icons.mic, size: 18, color: active ? tint : null),
            const SizedBox(width: 8),
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium?.copyWith(color: active ? tint : null))),
          ],
        ),
      ),
    );
  }
}

class _QueryCard extends StatelessWidget {
  final QueryResult result;
  final String meta;
  const _QueryCard({required this.result, required this.meta});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final q = result.query;
    String v(QueryRow r) => q.metric == Metric.count ? '${r.valueMinor} 笔' : fmtMoney(r.valueMinor, r.currency);
    final range = q.timeRange == null ? '' : '${q.timeRange!.from} 至 ${q.timeRange!.to}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GlassCard(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (range.isNotEmpty) Text(range, style: theme.textTheme.bodySmall),
                if (result.rows.isEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('没有匹配的交易', style: theme.textTheme.bodyMedium)),
                for (final r in result.rows)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        Expanded(child: Text(r.label)),
                        Text(v(r), style: theme.textTheme.titleMedium),
                        if (q.metric != Metric.count && q.metric != Metric.balance) Text('  ${r.count} 笔', style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                if (result.compareRows != null) ...[
                  const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Divider()),
                  Text('对比期 ${q.compareTo!.from} 至 ${q.compareTo!.to}', style: theme.textTheme.bodySmall),
                  for (final r in result.compareRows!)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Row(children: [Expanded(child: Text(r.label)), Text(v(r), style: theme.textTheme.titleMedium)]),
                    ),
                ],
                Padding(padding: const EdgeInsets.only(top: 8), child: Text('依据 ${result.matchedCount} 笔交易', style: theme.textTheme.bodySmall)),
              ],
            ),
          ),
        ),
        Padding(padding: const EdgeInsets.only(top: 4, left: 4), child: Text(meta, style: theme.textTheme.bodySmall)),
      ],
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// 量子组件布局后的高度，变了就回调（帧后回调，别在布局里 setState）。
class _MeasureHeight extends SingleChildRenderObjectWidget {
  final ValueChanged<double> onHeight;
  const _MeasureHeight({required this.onHeight, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasureHeight renderObject) => renderObject.onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  ValueChanged<double> onHeight;
  double? _last;
  _RenderMeasureHeight(this.onHeight);

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h != _last) {
      _last = h;
      WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(h));
    }
  }
}
