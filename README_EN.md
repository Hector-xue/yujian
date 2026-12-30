[![Yujian](docs/brand/cover.webp)](https://yujian.ivyea.com/?lang=en)

[简体中文](README.md) · English　 [Download v0.9.34](https://github.com/Hector-xue/yujian/releases/tag/v0.9.34) · [22-second walkthrough](https://yujian.ivyea.com/?lang=en#preview) · [Changelog](CHANGELOG.md)

# Yujian 余见

**How much can I spend today and still make it to payday?** Keep expenses, due dates and savings goals in a local ledger. Describe a purchase in Chinese, review the draft and see how it fits your budget. No account or ads. AI and self-hosted sync are optional. [AGPL-3.0](LICENSE).

<p align="center">
  <img src="docs/demo/home.webp" width="302" alt="December demo ledger with an estimate of daily spending money until payday">
  <img src="docs/demo/chat.webp" width="302" alt="Lunch draft for ¥28 and seven recorded food purchases totaling ¥699.50">
</p>

*Captured in the web release with the built-in sample ledger. Open either image for full size.*

## Follow one lunch payment

1. **Pick a build.** Most recent Android phones can use the [arm64 APK](https://github.com/Hector-xue/yujian/releases/download/v0.9.34/yujian-0.9.34-android-arm64.apk). [All downloads](https://github.com/Hector-xue/yujian/releases/tag/v0.9.34) include Android arm32, Windows x64 ZIP, Linux x64 tarball and a Web ZIP. Serve the extracted web files from a static web server. That ledger lives in browser storage. The first load needs network access for Flutter CanvasKit and fonts. Blocked requests can lead to a blank page or missing text.
2. **In 对话 (Chat), enter** `午饭花了28元，微信付的` (“Lunch cost ¥28, paid with WeChat”). Local rules identify a food expense. Check the amount, date and account. Confirm the draft to post it or dismiss it.
3. **Ask** `这个月餐饮花了多少` (“How much have I spent on food this month?”). In the screenshot, lunch is still pending. The total of ¥699.50 comes from seven posted transactions. Check the underlying entries to reconcile it.
4. **Plan for payday.** Enter your pay schedule, budget and bills to estimate daily spending money. [Goals](docs/demo/goals.webp) let you reserve money for a phone or a trip. By default this changes your spending allowance. If you choose a savings account, make the transfer yourself.

Repaying ¥1,000 creates a transaction. Declaring a ¥5,000 debt with monthly payments of ¥1,000 on the 15th creates a different draft. Yujian asks for missing details before you confirm the account. Check estimated card bills, repayment plans and financial summaries against your actual statements. Titles, weekly tasks and achievements reflect your records.

## Your year in Yujian

Choose **年度总结** (Year in review) in 更多 (More) or Chat → ＋. Swipe between years and tap a month for its details. The current year runs through today. Totals are separated by currency. Refunds reduce spending in the month received. Transfers and balance adjustments are excluded. 复制报告 copies the letter, monthly totals and category amounts.

The letter works offline with built-in templates. Only tapping 用 AI 写年度报告 or requesting a rewrite sends the configured model a summary of recorded months, entry counts, spending patterns and leading built-in expense categories. This request excludes amounts, accounts, merchants, notes, custom category names and individual entries. The AI letter stays in memory for this session. Ledger changes refresh the local report.

## What can run automatically?

- **Entry.** Local rules handle common expressions and multiple expenses per message. For harder cases, configure a model. Voice input and a downloadable offline speech pack are optional. You can change the assistant’s tone, delete memories and follow the system theme.
- **Android capture.** Enable notification access, payment screen detection via Accessibility or screenshot access separately. Start in confirmation mode. Smart mode can post unambiguous, non-duplicate payments with a known amount, merchant and account. Silent mode posts eligible entries and flags missing fields or possible duplicates. Optional notifications let you confirm, dismiss or undo entries.
- **Imports and migration.** WeChat and Alipay imports go to the inbox. CSV only covers transactions. Use a full backup to move devices and verify the restore. Protect local JSON and database exports. Export before clearing site data, reinstalling or uninstalling.

## What leaves your device?

Open 更多 → 隐私 (More → Privacy) for the [in-app disclosure](apps/yujian/lib/src/pages/privacy_statement_page.dart), network history and local-only mode. This mode suspends model requests, cloud speech, sync and automatic update checks. Your keyboard and system speech engine have separate network settings.

- Configured models may receive input, account and category names, merchants, amounts and recent transactions. Default masking covers some identifiers. Amounts may remain visible. Screenshot recognition runs locally by default. Model-assisted modes may transmit images. Cloud speech sends audio.
- Updates, resource downloads and feedback also use the network. Check attachments, contact details and text before sending.
- [Host your own sync and backup server](docs/self-hosting.md) with HTTPS and a dedicated token. The server can read changes by default. Set a separate sync passphrase for end-to-end encryption. Keep the backup passphrase safe.

## Develop and integrate

Start at the repository root. The Dart packages declare SDK ^3.6.0. Use a current stable Dart SDK and SQLite development libraries. App checks and releases use Flutter 3.47.7. The app requires Dart ^3.13.0 per [pubspec.yaml](apps/yujian/pubspec.yaml).

```bash
bash scripts/check.sh
cd packages/interpreter
dart run bin/corpus_eval.dart --mode rule --corpus ../../corpus/cases.json
dart run bin/yujian_cli.dart --db :memory:
```

Try the Chinese lunch message, then `y` to confirm, `:list` to inspect and `:quit` to close the temporary in-memory ledger. Rules need no credentials. For hybrid evaluation use `--mode hybrid` and set `YUJIAN_LLM_BASE_URL`, `YUJIAN_LLM_MODEL` and `YUJIAN_LLM_API_KEY` for an OpenAI-compatible test endpoint.

- [ledger_core](packages/ledger_core) uses integer minor units, timestamps with offsets and an audited `propose → commit` path. Entries determine balances, transfers net to zero and refunds link to the original transaction. The [interpreter](packages/interpreter) tries rules first and checks model-suggested amounts and account choices. [query_dsl](packages/query_dsl) validates queries before local execution.
- The [Flutter app](apps/yujian) uses [model adapters](packages/providers), [personas](docs/persona-development.md), [notification templates](docs/notification-templates.md) and a [sync client](packages/sync_client). The optional [Python service](server) handles sync, backup and device management. See the [contribution guide](CONTRIBUTING.md) and [roadmap](docs/ROADMAP.md).
- **MCP.** Download the Windows or Linux bundle or build from the repository root below. Keep bundled libraries alongside the executable. Configure a trusted stdio client with `--db` pointing to the ledger shown at the bottom of 更多 (More). Back up first. Avoid starting via `dart run` because build messages can corrupt stdout. Queries can read the ledger. The `propose_*` tools create drafts for confirmation in the app.

```bash
cd packages/mcp_server
dart pub get
dart build cli --target bin/yujian_mcp.dart -o build/mcp
```

The [release workflow](.github/workflows/release.yml) builds version tags and requires an external Android signing key. © 2026 Hector. If you offer a modified version over a network, follow the source availability requirements in [AGPL-3.0](LICENSE).

## Feedback and support

Use 更多 → 关于 → 反馈 (More → About → Feedback), open an [issue](https://github.com/Hector-xue/yujian/issues) or send a PR. Use fictional entries to reproduce problems. If the WeChat group code expires, check the official account for a fresh one. Donations are optional.

<p align="center">
  <img src="docs/assets/wechat-group-qr.png" width="29%" alt="WeChat group Ivyea 的精神股东们">
  <img src="docs/assets/wechat-official-account-qr.jpg" width="29%" alt="Ivyea official WeChat account">
  <img src="docs/assets/wechat-pay-qr.png" width="29%" alt="Support the author via WeChat Pay">
  <br>WeChat group · Official account · WeChat Pay
</p>

[Ivyea](https://ivyea.com/?lang=en)　[Monthly reviews in Note](https://note.ivyea.com/?lang=en) · [MCP with IvyeaAgent](https://agent.ivyea.com/?lang=en) · [Mendao community](https://ivyea.com/mendao/?lang=en)
