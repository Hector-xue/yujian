[![余见 Yujian](docs/brand/cover.webp)](https://yujian.ivyea.com/)

简体中文 · [English](README_EN.md)　 [下载 v0.9.34](https://github.com/Hector-xue/yujian/releases/tag/v0.9.34) · [看 22 秒实录](https://yujian.ivyea.com/#preview) · [更新日志](CHANGELOG.md)

# 余见 Yujian

**下次发薪前，今天还能花多少？** 余见把日常开支、还款日和储蓄目标放进一本本地账本。用中文说出一笔消费，核对草稿，再看这笔钱会怎样影响接下来的预算。免注册、无广告，AI 与自建同步均可选，代码按 [AGPL-3.0](LICENSE) 开源。

<p align="center">
  <img src="docs/demo/home.webp" width="302" alt="12 月示例账本，首页按发薪日计算今天还能花多少">
  <img src="docs/demo/chat.webp" width="302" alt="午饭 28 元待确认，本月餐饮 7 笔 699.50 元">
</p>

*网页发行版实拍，用的是内置示例账本。点开图片可查看原图。*

## 从一顿午饭开始

1. **选安装包。** [Android arm64](https://github.com/Hector-xue/yujian/releases/download/v0.9.34/yujian-0.9.34-android-arm64.apk) 适合大多数新手机。[全部下载](https://github.com/Hector-xue/yujian/releases/tag/v0.9.34)还提供 Android arm32、Windows x64 ZIP、Linux x64 压缩包和 Web ZIP。网页版需把解压目录放在静态 Web 服务上，账本保存在浏览器中。首次打开需要联网加载 Flutter CanvasKit 和字体，受限网络可能导致空白页或文字缺失。
2. **在「对话」输入**「午饭花了28元，微信付的」。图中本机规则识别出餐饮支出，微信支付。先看金额、日期和账户，确认后才计入流水。忽略草稿就不会记这笔。
3. **接着问**「这个月餐饮花了多少」。图里午饭还没确认，账本只统计已记的 7 笔，共 699.50 元。查询按记录汇总，可以回到流水核对。
4. **安排下次发薪前的开销。** 填好发薪日、预算和到期账单，首页就能估算每天的余量。[目标页](docs/demo/goals.webp)可以为换手机或旅行预留一笔钱。默认只从可花额度里划出，指定了储蓄账户也需要自己转账。

「还了白条 1000」是一笔交易，「欠白条 5000，每月 15 号还 1000」是登记负债。建档时缺少的信息会继续问，确认后才建。信用卡账单、还款计划和资产体检按录入的条款和日期估算，请与实际账单核对。称号、周任务和成就跟随真实记录变化。

## 写给这一年的你

在「更多」或「对话 → ＋」点**年度总结**，左右滑动看往年。今年统计到今天，点月份可以回看月度统计。报告按币种分别展示，退款在到账月份抵扣支出，转账和余额调整不计入。点「复制报告」可带走年度信、收支和分类金额。

没配模型也有一封根据账本写成的信。只有主动点「用 AI 写年度报告」或重写时，才会向已配置的主模型发送月份、笔数、收支变化和主要支出的内置分类。金额、账户、商户、备注、自定义分类名和交易明细都留在本机。AI 撰写的文字只保留在本次运行的内存里，账本变动后按新记录重新生成本机版。

## 哪些事可以自动做

- **日常记账**支持一句多笔。常见表达由规则处理。可配置模型辅助识别复杂输入，也可以使用语音或下载离线语音包。人格改变回复风格，记忆可以删除，主题支持跟随系统切换深浅色。
- **Android 自动记账**需要分别授权支付通知监听、支付页识别（无障碍）或截图读取。先试确认模式。智能模式可自动记下金额、商户和账户明确且不重复的交易，静默模式会自动提交可入账的交易，缺字段或疑似重复时再询问。可选开启「记账后弹通知」，在通知里确认、忽略或撤销。
- **导入与换机**时，微信或支付宝账单先进入收件箱。CSV 只包含交易，换机请用「完整备份」并验证恢复。清理站点数据、重装或卸载前先导出，妥善保管本地 JSON 或数据库备份。

## 数据如何离开设备

在「更多 → 隐私」查看[应用内声明](apps/yujian/lib/src/pages/privacy_statement_page.dart)、出网记录和纯本地模式。纯本地模式会停用模型、云端语音、同步及自动版本检查。系统输入法和系统语音服务有各自的联网设置。

- 接入模型后，可能发送输入、账户和分类名、商户、金额及近期交易等相关上下文。默认脱敏会处理部分标识符，金额仍可能保留。截图默认本机识别，选择模型辅助后可能发送图像。云端语音会发送音频。
- 更新、资源下载和主动反馈也可能联网。提交反馈前先检查文字、联系方式和附图。
- [自建同步与备份](docs/self-hosting.md)使用自己的服务器，部署时使用 HTTPS 和独立令牌。默认同步变更可由服务器读取，另设同步加密口令才启用端到端加密。请单独保存备份口令。

## 开发与接入

从仓库根目录开始。纯 Dart 包声明 SDK ^3.6.0，建议用当前稳定版和 SQLite 开发库。应用检查和发行使用 Flutter 3.47.7，应用要求 Dart ^3.13.0，见 [pubspec.yaml](apps/yujian/pubspec.yaml)。

```bash
bash scripts/check.sh
cd packages/interpreter
dart run bin/corpus_eval.dart --mode rule --corpus ../../corpus/cases.json
dart run bin/yujian_cli.dart --db :memory:
```

CLI 输入上面的午饭示例，用 `y` 确认、`:list` 查看、`:quit` 退出，内存库随进程关闭。规则模式无需密钥。混合回归用 `--mode hybrid`，通过环境设置 `YUJIAN_LLM_BASE_URL`、`YUJIAN_LLM_MODEL` 和 `YUJIAN_LLM_API_KEY`，使用兼容 OpenAI 的测试端点。

- [ledger_core](packages/ledger_core) 用最小货币单位整数和带偏移的时间，`propose → commit` 保留审计链，余额由流水推导。转账两端合计为零，退款关联原交易。[解析器](packages/interpreter)先尝试规则，模型辅助时校对金额和可选账户。查询由 [query_dsl](packages/query_dsl) 校验后在本机执行。
- [Flutter 应用](apps/yujian)连接[模型适配器](packages/providers)、[人格包](docs/persona-development.md)、[通知模板](docs/notification-templates.md)和[同步客户端](packages/sync_client)。可选 [Python 服务端](server)负责同步中转、备份及设备管理。开发约定见[贡献指南](CONTRIBUTING.md)和[路线图](docs/ROADMAP.md)。
- **MCP** 可用发行页的 Windows 或 Linux 包，或在仓库根目录执行下面的构建。解压后保留配套库。将可执行文件配成 stdio 服务，参数 `--db` 指向「更多」页底部列出的数据库。请先备份并只连接信任的客户端。避免用 `dart run` 启动，构建提示可能污染标准输出。查询可读账本，`propose_*` 只提交草稿，需在应用内确认。

```bash
cd packages/mcp_server
dart pub get
dart build cli --target bin/yujian_mcp.dart -o build/mcp
```

[发行工作流](.github/workflows/release.yml)按版本标签构建，Android 正式签名需要仓库外的密钥。代码 © 2026 Hector，修改后通过网络向用户提供服务时请遵守 [AGPL-3.0](LICENSE) 的源码提供要求。

## 交流与支持

在「更多 → 关于 → 反馈」联系作者，或提交 [Issue](https://github.com/Hector-xue/yujian/issues) 和 PR。请用虚构账单复现问题。微信交流群「Ivyea 的精神股东们」的群码可能过期，失效时请通过公众号获取新码。也可以自愿扫码请作者喝杯咖啡。

<p align="center">
  <img src="docs/assets/wechat-group-qr.png" width="29%" alt="微信群 Ivyea 的精神股东们">
  <img src="docs/assets/wechat-official-account-qr.jpg" width="29%" alt="Ivyea 公众号">
  <img src="docs/assets/wechat-pay-qr.png" width="29%" alt="微信赞助作者">
  <br>微信群 · 公众号 · 微信赞助
</p>

[Ivyea 全系列](https://ivyea.com/)　[用 Note 写月度复盘](https://note.ivyea.com/) · [用 IvyeaAgent 连接 MCP](https://agent.ivyea.com/) · [门道社区](https://ivyea.com/mendao/)
