# tomato-shrieker 開発ガイド

🔴🔴 **このファイルは自動ロードされるが、下のファイルはされない。**⚠⚠ **「書いていない」と判断する前に、該当するファイルを開くこと。**

| 読むファイル | いつ読むか |
| --- | --- |
| [monitoring.md](monitoring.md) | 🔴 **`/healthz` / `/status.json` / `source_run_log` / `monitor:` 設定に触れるとき。**監視が赤い・緑すぎる話もここ |
| [acknowledgement.md](acknowledgement.md) | 🔴 **`silence_tolerance`（サイレント不発）と `bin/shrieker source ack`（確認で緑に戻す）に触れるとき。**#1772 で monitoring.md から分けた |
| [sources.md](sources.md) | 🔴 **`config/sources/*.yaml` を読む・書くとき。**⚠ 実体は gitignore で **oscura にしかない** |
| [daemon.md](daemon.md) | 🔴 **daemon の起動・停止・`source reload` / `bin/shrieker` を叩くとき、本番を操作するとき** |
| [sync スキル](../.claude/skills/sync/SKILL.md) | 🔴 **「進捗を同期してください」と言われたとき**（#1577 で `docs/sync.md` から移した。同梱スクリプトは `scripts/`） |
| [release](../.claude/skills/release/SKILL.md) / [release-review](../.claude/skills/release-review/SKILL.md) / [release-validation](../.claude/skills/release-validation/SKILL.md) / [deploy](../.claude/skills/deploy/SKILL.md) スキル | 🔴 **リリースするとき・本番へデプロイするとき**（#1577 で移した。明示呼び出しのみ） |
| [doc-maintenance スキル](../.claude/skills/doc-maintenance/SKILL.md) | **docs・スキル・メモリ・Wiki を棚卸しするとき**（不定期。明示呼び出しのみ） |

⚠ **迷ったら `grep -rn <語> docs/ .claude/skills/` でまとめて引く。**

## プロジェクト概要

投稿のソース・投稿先・スケジュールの3要素を組み合わせた、単純なつぶやきボットエンジン。
複数のボットを1インスタンスで管理できる。

- **技術スタック**: Ruby 4.0 / Rufus::Scheduler / SQLite3 (Sequel ORM)
- **投稿先**: Mastodon, Misskey, LINE, PieFed, Nostr, Webhook (Slack, Discord等)
- **ginseng-\*系gem**: 自作フレームワーク。必要に応じて全て更新してよい

## ブランチ戦略

⚠ **Issue 駆動・ブランチ命名（`fix/<issue>-<slug>`）・`gh pr create --base` の明示は [ginseng-style の workflow.md](https://github.com/pooza/ginseng-style/blob/main/docs/workflow.md) が正本。**ここに書き写さない。

| ブランチ | 目的 |
| --- | --- |
| `main` | リリース済み安定版（デフォルト）。**本番のデプロイ対象**＝ここへマージするのは必ずリリース |
| `develop` | 開発ブランチ。日常の作業はここで行う |

### リリースフロー

🔴 **手順の正本はスキル**（#1577 で移した。どれも外へ書く step を含むので**明示呼び出しのみ**）。

| スキル | 中身 |
| --- | --- |
| [release](../.claude/skills/release/SKILL.md) | 全体の手順（develop → main の PR・タグ・リリース・docs と Wiki の追従） |
| [release-review](../.claude/skills/release-review/SKILL.md) | リリース前の 5 観点並列レビュー |
| [release-validation](../.claude/skills/release-validation/SKILL.md) | リリース直前の手動検証（テンプレートとスクリプトを同梱） |
| [deploy](../.claude/skills/deploy/SKILL.md) | 本番（oscura）へのデプロイと確認 |

- `config/application.yaml` の `/package/version` がバージョンの正本。**マイルストーンの着手時に bump する**
- ⚠ **本番に出す＝リリースする。**タグを打っていない版を本番へ出さない

### マイルストーンのサイズ

⚠ **正本は [ginseng-style の workflow.md](https://github.com/pooza/ginseng-style/blob/main/docs/workflow.md)。**ここには tomato での運用だけ書く。

- `size:S`（重み 1・50 行未満）/ `size:M`（3・50〜200 行）/ `size:L`（8・200 行超）を**全 Issue に付ける**。2026-08-21 に open 全件へ遡及付与した
- **1 マイルストーンの目安は 20〜25 重み。**超えたら Issue を次のマイナーへ送る
- ⚠ **大物（`size:L`）は 1 マイルストーンに 1 件まで**

重みの合計はこれで出せる。

```sh
gh issue list --state open --limit 60 --json number,milestone,labels \
  --jq '.[] | "\(.milestone.title // "未割当") \(.labels | map(.name) | map(select(startswith("size:"))) | join(""))"' \
  | awk '{w = $2=="size:S" ? 1 : $2=="size:M" ? 3 : $2=="size:L" ? 8 : 0; n[$1]++; c[$1]+=w} \
         END {for (k in c) printf "%s: %d 件 / 重み %d\n", k, n[k], c[k]}' | sort
```

### リリースノート

- セキュリティアップデート（gem のパッチ更新等）は、実質的に影響がなくてもリリースノートに記載する
- マイナーリリース: 通常の機能追加・改善
- パッチリリース: 致命的な不具合やセキュリティ修正時のみ

### Dependabot PR の取り扱い

`dependabot.yml` で `open-pull-requests-limit: 0` に設定しており、通常のバージョン更新PRは自動作成されない。**セキュリティアドバイザリ由来のPRのみ**が自動生成される（GitHub の仕様としてセキュリティアラートは `open-pull-requests-limit` の制限を受けない）。

対応フローは2パターン:

1. **未対応の場合**: PRをそのままマージする
2. **`bundle update` 等で対応済みの場合**: 「Already included via bundle update in commit xxxxx」とコメントしてクローズする

判断基準: Gemfile.lock の該当 gem バージョンが、PRで提示されたバージョン以上かどうかを確認する。

**緊急性の判断**: SA の severity 表記 (high 等) は CVSS ベースの汎用評価であり、tomato-shrieker での実発火可能性とは別レイヤで評価する。外部入力を扱う gem（フィード解析の nokogiri 等）は警戒、未使用 gem（net-imap 等）や信頼できない入力経路の無い gem（erb 等）は実害が薄い。実発火経路が薄ければ単独ホットフィックスを切らず、次の通常リリースに Gemfile.lock 更新として含めれば十分。

## アーキテクチャ

### 3要素モデル

```
Source (データソース) → Shrieker (投稿先) → Schedule (スケジュール)
```

### Source サブクラス

| クラス | 継承元 | 用途 |
|--------|--------|------|
| FeedSource | Source | RSS/Atom フィード (Feedjira) |
| CommandSource | Source | シェルコマンド出力 |
| TextSource | Source | 静的テキスト |
| GoogleNewsSource | FeedSource | Google News 検索 |
| GitHubRepositorySource | FeedSource | GitHub リリース/コミット |
| IcalendarSource | Source | カレンダーイベント (Google, iCloud等)。URL のほか、コマンドの出力も読める |
| YouTubeChannelSource | FeedSource | YouTube チャンネル動画 |

### Shrieker サブクラス

| クラス | 基底 | 用途 |
|--------|------|------|
| MastodonShrieker | Ginseng::Fediverse::MastodonService | Mastodon/Pleroma |
| MisskeyShrieker | Ginseng::Fediverse::MisskeyService | Misskey |
| LineShrieker | Ginseng::LineService | LINE メッセージング |
| PiefedShrieker | Ginseng::Piefed::Service | PieFed コミュニティ投稿 |
| NostrShrieker | (独自実装) | Nostr イベント ⚠ **動作保証対象外** |
| WebhookShrieker | SlackService | Webhook (Slack, Discord等) |
| TsunagalWebhookShrieker | WebhookShrieker | matrix-webhook 宛（`type: tsunagal`・[sources.md](sources.md)） |

⚠ **NostrShrieker は動作保証の対象外。**運用者が使っておらず、実運用での検証経路が無いため。リリース前検証（[release-validation スキル](../.claude/skills/release-validation/SKILL.md)）にも含めない。

**ただし打ち切りではなく「報告があったら対応する」ステータス。**こちらから能動的に検証したり先回りして直したりはしない、という意味であって、報告された不具合を放置するわけではない。対応のトリガーは **issue での報告**と **Codex レビューの指摘**の 2 つ。

実例: 4.4.0 で Codex が「全リレー失敗でも配信成功として計上される」を P1 で指摘 → 本番の nostr 宛先は 0 件だったが、この方針に沿って `4a20bf5` で修正した。4.18.0 では、リレーが受理（NIP-20 の `OK`）を返すまで待つようにした（#1479・待つのは `/nostr/publish/timeout/seconds`＝ 10 秒まで）。

## 重要な設計判断

### コマンドを走らせるソース（CommandRunner）の子プロセス実行

📌 **コマンドの組み立てと実行は `CommandRunner`（`app/lib/tomato_shrieker/source/command_runner.rb`）にあり、`CommandSource`（出力をそのまま投稿）と `IcalendarSource`（`/source/ical/command`・出力を iCalendar として読む・#1691）が共有する。**下の注意は両方に当てはまる。違うのは設定の置き場所（`/source` と `/source/ical`）だけ。

子プロセスへ渡す環境は ginseng-core の `CommandLine#spawn_env`（`Bundler.unbundled_env` に `child_env` を重ねたもの）で、親の RUBYOPT, GEM_HOME 等は漏れない。🔴 **`Bundler.with_unbundled_env` で囲まない（#1715）。**プロセス全体の `ENV` を差し替えて戻すので、並列のスレッド（`register` は `Parallel.map`）が差し替え後の `ENV` を控えて戻しうる。ginseng-core 4.2.0 から `CommandLine` 自身も `ENV` に触らない。
ただし `command.env['BUNDLE_GEMFILE']` は引き続き必要（子プロセスに正しい Gemfile 位置を教える役割）。

⚠ **子プロセスは本体と同じ Ruby で動き、サテライト側の `.ruby-version` は無視される。**`RBENV_VERSION` は ginseng-core の `CommandLine` が子へ渡す環境から外す（`UNSET_ENV_KEYS`）が、`PATH` はそのまま渡り、rbenv が本体の版の bin を先頭に置いているので同じ Ruby が選ばれる。サテライトの gem は本体と同じバージョンの gem ディレクトリに入っている必要がある（[deploy スキル](../.claude/skills/deploy/SKILL.md) 参照）。

⚠ **`register` の自動 `bundle_install` は `bundler?`（コマンドが `bundle` または `bundler` で始まる）が真のときだけ走る。**⚠ 真になるのは**配列で書いたとき**だけ（文字列は `sh -c …` に包まれるので偽）。`bin/loquat.rb` のように直接実行する定義では走らないので、サテライトの `bundle install` はデプロイ手順の側で担保する。📌 **代わりに `register` は `dir` で `bundle check` を走らせ、依存が欠けていればログと Sentry に出す（起動は止めない・直さない・#1477）。**デプロイ前の確認（deploy スキルの `pending_sources.sh`）も同じ検査を通す。

🔴 **動作確認のつもりで設定どおりのコマンドを手で叩いてはいけない。**サテライト側が「通知済み」状態を持っていることがあり、実行しただけで**次の定期実行ぶんを食い潰す**。実例: `loquat reserves` は `-n`（保存しない）を付けないと `tmp/cache/reserves-*.json` を更新するので、`precure-reserve`（`-n` なし）を手動実行すると未告知の予約が投稿されないまま消える（2026-08-04 に発生。キャッシュを消して再告知した）。⚠ **`dqdai-reserve` には `-n` が付いており、同じ `loquat reserves` でも挙動が違う。**復旧確認は各ソースの定義を読んでから、副作用のない形（`-n` 相当があるか / 冪等か）を確かめて行う。

### ginseng-\* gem のデフォルトブランチ

全て `main` に統一済み。Gemfile で `branch: 'main'` を明示指定する。⚠ **`ginseng-style`（development）だけはタグで固定する**（`tag: 'v1.1.x'`）。追随のしかたは [sync スキル](../.claude/skills/sync/SKILL.md) の「ginseng-* のピン棚卸し」。

## 設定構造

- `config/application.yaml` — デフォルト設定
- `config/local.yaml` — ローカル上書き（git 管理外）。ソース種別ごとの既定値（`/source_defaults`）もここに書く（[sources.md](sources.md)）
- `config/sources/*.yaml` — ソース定義（動的読み込み）。⚠ **git 管理外**（運用ホスト上の実物・資格情報が入る）
- `test/sources/*.yaml` — **テスト専用のソース定義**。⚠ **`Environment.test?` の間だけ読む (#1593)**
- `config/schema/base.yaml` — JSON Schema によるバリデーション

設定アクセスは Ginseng のスラッシュ記法: `config['/path/to/key']`

### テスト専用のソース定義 `test/sources/` (#1593)

🔴 **`config/sources/` は git 管理外なので、CI にはソース定義が 1 件も無い。**その状態では
`Source.all do |source| ... end` の形のテストは**ブロックが 1 度も回らず、何も確かめずに緑になる**
＝ ⚠⚠ **失敗しないのではなく、実行されていない。**実測で CI の assertion は手元の **56%**
（643 / 1142）しかなかった。

- ⚠ **`config/sources/` を git 管理に変えてはいけない。**運用ホスト上の実物で、資格情報が入る
- ⚠ **`test/sources/` に本物の資格情報を書かない。**`Environment.test?` の間は
  `Source#deliver` が配信をスキップする（テンプレートだけ描画する）ので、トークンは
  **「形として存在する」だけでよい**
- ⚠ **Nostr 宛先は置いていない。**docs が「動作保証の対象外」としており、**秘密鍵を
  リポジトリに置きたくない**ため。`NostrShriekerTest` は omission のままが正
- 📌 **読み込みは `Config#source_dirs`。**`ENV['TEST']` を立てるのは `TestCase.load` だけなので、
  本番・開発の実行では読まれない（`rake config:lint` や `bin/shrieker` でも読まれない）
- 🔴 **この仕掛けが外れても「落ちない」ので、保証そのものにテストがある**
  （`ConfigTest#test_test_sources_are_loaded` / `#test_test_sources_are_not_loaded_outside_test`）
- 🔴 **テストの中でソース定義を書くときは `Config.scratch_sources_dir` へ (#1573)。**
  プロセスごとの一時ディレクトリ（リポジトリの外）で、テスト時だけ読み、終了時に消える。
  ⚠⚠ **実 `config/sources/` へ書かない。**途中で落ちると残り、次の起動か `source reload` で
  本番のスケジューラに登録される。⚠ テストファイルの `at_exit` は掃除に使えない
  （テストの実行自体が test-unit の `at_exit` なので、後から登録したものが**先に**走る）。
  📌 読み込ませない書き込み先（CLI の `sources_dir` を差し替える `test/source_command_file.rb`）は
  `Dir.mktmpdir` でよい（`Config` が読まないので登録されない・#1781）

### テストの罠

どれも実際に踏んだもの。

- 🔴 **`rake test` は同時に 2 本走らせない。**DB を共有しているので、並走すると偽のエラーが出る（#1573 の後も 2〜9 件）。レビューのエージェントを並列で回すときも、エージェントには走らせない
- 🔴 **結果は本数も見る (#1668)。**テストの途中で `exit` が呼ばれると、残りが走らないまま「0 failures・100% passed」で終わっていた（410 → 137 本になったのを本数で気づいた。CI は本数を見ない）。📌 ginseng-core 4.2.0 からはそのテストの失敗になり、読めなかったテストファイルも失敗として残る（`TestCase.load` が `report_load_errors` を呼ぶ）。⚠ `exit!`・fork した子の `exit`・`assert_raise(SystemExit)` で受けるものには効かないので、本数は引き続き見る。CLI の終了コードは `exit` ではなく `Thor::Error` で返す
- **omissions が増えていたら、書いたテストが走っていないことを疑う。**Shrieker のテストクラスは `disable?` でケースごと省略される（#1520）
- **CI は `config/local_sample.yaml` を `config/local.yaml` へ写してから走る。**設定を壊すテストは、強い basename からキーを消すのではなく `nil` で上書きする。🔴 **手元でも同じく写してから回す（4.20.0）。**`Scheduler.digest` が `/crypt/password` を鍵にするので（#1761）、`config/local.yaml` が無いと Scheduler まわりが `ConfigError` で 31 本落ちる
- **`Sentry.initialized?` は Sentry 自身の singleton class に生えている。**`remove_method` で戻すと本物ごと消えるので、元の `Method` を保存して差し戻す
- **`stub_request(...).to_return(body: <組み立て>)` は、本文の組み立てで例外が出ると、応答を定義していない stub だけが残って空の 200 を返す。**本文を先に組んでから登録する
- **保護を確かめるテストは「1 行に 1 系統」に分ける。**prune の保護（5 系統）を 1 行に兼ねさせると、どれかの保護を外しても緑のまま
- 🔴 **設定のテストはキーを手で書かず、`config/local.yaml` と同じ形から `key_flatten` を通す（4.19.0）。**`Config` はキーを小文字にして持つ。`config['/source_defaults/TextSource/...'] = v` と入れると、実物では 1 度も当たらないコードが緑になった
- **tomato に Timecop は無い。**時刻を差し替えるなら `Time.now` を stub する。⚠ `Time#utc` は破壊的なので、同じ `Time` を返すと途中で UTC に変わる（`{fake.dup}` で返す）

### Schema 設計の指針 (required の意味論)

ginseng-core v1.15.23 (#477) 以降、`Config#errors` は merged config (application.yaml + local.yaml) を検証する。これに伴い required の意味は **「merged 後の最終 config に必ず存在すべきキー」** に統一されている。

「local.yaml で必ず上書きすべき値 (= 既定値のままでは本番投入させない)」を schema で守りたいときは、custom validator を作らずに以下の組み合わせで実現する:

1. `application.yaml` で該当キーを `null` にする
2. `schema` で該当キーを `required` + 必要なら `type: string` / `minLength` 等を指定
3. `Hash.deep_merge` の `compact` が null をドロップするので、local.yaml で上書きされない限り merged config に該当キーが存在せず、required 違反になる

逆に **既定値が application.yaml に埋まるキーを top-level required に置いても無意味** (常に通る)。実例: `/crypt/password` は application.yaml で `null`、schema で `/crypt` の `required: [password]`。

## CI

GitHub Actions (`.github/workflows/test.yml`):

- Ruby 4.0 / Ubuntu
- `config/local_sample.yaml` を `config/local.yaml` へ写す → `bundle install` → `rake bundle:update`（⚠ **ginseng-* を main の先頭へ上げてから走る**＝手元の `Gemfile.lock` とは版が違いうる）→ `rake bundle:check`
- `bundle exec rake migration:run` → `bundle exec rubocop` → `bundle exec rake config:lint` → `bundle exec rake test`

## ディレクトリ構成（主要）

```text
app/lib/tomato_shrieker/
  source/         # データソース (7種)
  shrieker/       # 投稿先
  daemon/         # SchedulerDaemon
  model/          # Entry・SourceRunLog・SilenceAck (Sequel::Model)
  service/        # SlackService, MulukhiyaService
  cli/            # CLI コマンド (Thor)
  monitor/        # 監視用 HTTP (MonitorApp / MonitorServer)・SourceStatus・SourceCollisions
app/migration/     # Sequel のマイグレーション（起動時に自動で当たる・CI は rake migration:run）
app/task/
  migration.rb    # DB マイグレーション
  bundle.rb, config.rb, test.rb  # ビルド系 rake タスク
bin/
  shrieker             # CLI エントリポイント (`bin/shrieker help source` で一覧。source list/status/collisions/
                       # add/edit/delete/enable/disable/validate/reload/ack/fetch/shriek/touch/clear)
  scheduler_daemon.rb  # デーモンエントリポイント
config/
  application.yaml     # メイン設定
  sources/             # ソース定義 YAML
  sample/              # systemd/rc.d サンプル
views/                 # ERB テンプレート (common, title, calendar, summary等)
test/                  # テストファイル
```

## コーディング規約

⚠ **正本は [pooza/ginseng-style](https://github.com/pooza/ginseng-style)。** ここに書き写さないこと。

| ドキュメント | 内容 |
| --- | --- |
| [docs/ruby.md](https://github.com/pooza/ginseng-style/blob/main/docs/ruby.md) | Ruby の書き方（暗黙の return を使わない、テストの `disable?` パターン、文字列のエンコーディング） |
| [docs/workflow.md](https://github.com/pooza/ginseng-style/blob/main/docs/workflow.md) | Issue 駆動・ブランチ・サイズラベル・リリース前レビュー・`ginseng-*` の変更手順 |
| [docs/writing.md](https://github.com/pooza/ginseng-style/blob/main/docs/writing.md) | 表記規約（用語・パスとキーの書き方・⚠ マーカーの使い方） |
| [docs/rationale.md](https://github.com/pooza/ginseng-style/blob/main/docs/rationale.md) | なぜ正本化したか |
| [docs/skills.md](https://github.com/pooza/ginseng-style/blob/main/docs/skills.md) | スキルの置き方・自動起動の可否。⚠ **Codex レビューの採否・返信・待ち方の正本は [codex-review スキル](https://github.com/pooza/ginseng-style/blob/main/plugins/ginseng/skills/codex-review/SKILL.md)** |

RuboCop の設定も同じ gem が持つ（`.rubocop.yml` は `inherit_gem` で差分だけ）。⚠ **共通に見える緩和をこちら側に足さないこと。** 共通化したい場合は ginseng-style に Issue を立てる。

トマトすぐ死ぬ固有:

- テスト: test-unit (`TomatoShrieker::TestCase` 基底クラス)
- `.rubocop.yml` に残している差分は `TargetRubyVersion` と `rubocop-sequel`（`Sequel/*`）だけ

### 資格情報のマスクは `Ginseng::Masking` に任せる

- **利用側で同じものを書かない。**伏せる対象の一覧が 2 か所に分かれて、必ずずれる。public なのは `mask` / `mask_url` / `mask_urls_in` だけ
- **通せなかったら出さない（fail closed）。**Sentry はイベントを捨て、`Package.error_message` は例外のクラス名だけを残す。素通しで送るほうが事故が大きい
- ⚠ **`to_utf8` の後でマスクを通す。**不正なバイト列のまま `gsub` すると `ArgumentError` になり、マスクごと素通りする
- ⚠ 資格情報を含まない URL は残す（`channel_id` まで消すと、どのフィードが壊れたのか分からなくなる）
- **テストは「マスクを呼んでいる」ではなく「出力に含まれていない」を見る。**Sentry は `event.to_json_compatible.to_json`（実際に送られる形）で確かめる

### 例外メッセージは `Package.error_message` を通す

🔴 **例外メッセージを保存・レスポンス・ログに載せるときは、直接埋め込まず `Package.error_message(error)` を通す**（#1469）。

⚠ **Sequel / SQLite の例外メッセージは ASCII-8BIT で上がる。**日本語を含む SQL が失敗すると `"#{error.class}: #{error.message}"` は非 ASCII バイトを持つ ASCII-8BIT 文字列になる。

| 中身 | json 2.x | json 3.0 | UTF-8 文字列との `<<` |
|------|----------|----------|----------------------|
| 妥当な UTF-8 バイト | 警告のみ（通る） | **例外** | **`Encoding::CompatibilityError`** |
| 不正バイト | **`JSON::GeneratorError`** | 例外 | 同上 |

⚠ **ASCII-8BIT では `valid_encoding?` が常に true** なので、検査で分岐しても意味がない。`Package.error_message` は `String#to_utf8`（`force_encoding` してから `scrub`）で無条件に倒す。

🔴 **この経路が通るのは異常時だけなので、壊れていても平常時には気付けない。**とくに `rescue` 節の中で例外メッセージを組み立てるところは、**エラーを報告しようとして同じ例外を踏む**構造になりやすい。`rescue` の中でも必ず通す。

⚠ **保存側だけでは足りない。**正規化を入れる前に書かれた行が DB に残るので、`SourceRunLog#error_message` は読み出し側でも正規化する。

## 運用ルール

### Sentry コメント運用

Sentry イシューをクローズせず経過観察とする場合、その意図を Sentry イシューのコメントに記録する。「経過観察」「再発待ち」「次バージョンで対応予定」など、クローズしない理由を明記し、単なる放置と区別できるようにする。

### 投稿先ごとのテスト厚みの非対称

🔴 **運用者は Webhook（モロヘイヤ経由）しか使っていないが、Mastodon / Misskey の API へ直接投稿している外部ユーザーがいる。**その結果、**利用者がいる経路のテストがいちばん薄い**という逆転が起きている。

本番の有効な 66 ソースの内訳（2026-12-12 実測。2026-08-06 の 40 ソースのときも同じ形）:

| Shrieker | 本番での使用 | 外部ユーザー |
|----------|--------------|--------------|
| WebhookShrieker（モロヘイヤ経由） | **66 件すべて** | — |
| MastodonShrieker（直接） | **0 件** | 🔴 **いる** |
| MisskeyShrieker（直接） | **0 件** | 🔴 **いる** |
| LineShrieker | 2 件 | — |
| PiefedShrieker | 0 件 | 不明 |
| NostrShrieker | 0 件 | 別枠（下記） |

⚠ **運用者の目線だけで優先度を決めると、直接経路が永久に検証されないまま残る。**Mastodon / Misskey に触れる変更は、本番で 0 件だからといって影響が小さいと判断しない。📌 4.18.0 から、リリース前検証でステージングへ直接投稿・モロヘイヤ経由の両方を実際に通す（[release-validation スキル](../.claude/skills/release-validation/SKILL.md) の 4a・#1481）。📌 4.20.0 から、chubo2 の fedi-test-harness（バニラの Mastodon / Misskey）を手元で立てると、`test/fedi_harness.rb` が直接経路で実際に投稿して読み返す（#1451）。`set -a; source ~/repos/chubo2/fedi-test-harness/mastodon/.env.test; source ~/repos/chubo2/fedi-test-harness/misskey/.env.test; set +a` してから `rake test`（⚠ `source` は 1 回に 1 ファイル。`{mastodon,misskey}` で 2 つ渡すと 2 つ目は引数になり、Misskey のテストが黙って省略される）。⚠ 環境変数が無ければ省略（CI も）。⚠ 使い終わったらハーネスは `scripts/stop.sh` で止める（3000 番はモロヘイヤも使う）。

📌 4.21.0 から、**モロヘイヤ経由（WebhookShrieker → モロヘイヤ → Mastodon）**も同じテストで実際に通す（#1452）。ハーネスの Mastodon を立てたあと `test/harness/mulukhiya.sh up` でモロヘイヤを前段に立て、書き出された `~/.cache/tomato-shrieker/mulukhiya-harness/.env.test` も `source` する。終わったら `test/harness/mulukhiya.sh down`。📌 4.22.0 から **Misskey 経由**も通す（#1789）。ハーネスの Misskey を立てて `test/harness/mulukhiya.sh up misskey`（書き出す変数は `MULUKHIYA_MISSKEY_WEBHOOK_URL`）。⚠ モロヘイヤは 1 つだけ立てる＝向け先を変えるときは `down` してから `up`。⚠ 応答は Misskey の `createdNote` の形で、公開範囲はモロヘイヤが Misskey の語に直す（`unlisted` → `home`）。

- モロヘイヤのリリースタグ（既定は最新・`MULUKHIYA_VERSION` で指定）を `~/.cache` の下へ取り出して puma を `127.0.0.1:3018` で動かす。⚠ **開発機の `~/repos/mulukhiya-toot-proxy`（モロヘイヤ側の作業ツリー）には触れない**。モロヘイヤにコンテナは無い
- webhook の URL はモロヘイヤの `/mulukhiya/api/config` から取る。⚠ 返る URL は Mastodon のホスト名（本番は nginx が `/mulukhiya` を振る）なので、スクリプトがモロヘイヤの待ち受けへ差し替える
- ⚠ sidekiq と streaming は立てないので `/mulukhiya/api/health` は 503 のまま。webhook の投稿は同期で済むので関係ない

⚠ **Nostr をこの非対称と同列に扱わない。**Nostr にも外部ユーザーはいるが、下記のとおりテスト責任の所在が違う。

### Nostr のテスト責任

Nostr 対応は外部ユーザーのリクエストで実装された機能。動作確認・テストの責任はリクエスト元ユーザーが負う（伝達済み）。不具合があれば対応するが、積極的なテストは行わない。

⚠ **Mastodon / Misskey の直接経路との違いは「テスト責任を引き受けたかどうか」。**直接経路は tomato-shrieker が責任を持つ中核機能で、薄いテストは埋めるべき欠落。Nostr はリクエスト元が責任を負う合意があるので、報告ベースの受動対応でよい。

## 過去のリリース計画

- 4.0 の計画・設計メモは [archive/v4-plan.md](archive/v4-plan.md) に保存（2026-04-19 に v4.0.0 リリース完了）
- 4.1.0 以降の進捗は GitHub の Issue / Milestone で管理する

## 情報の記載先ルール

⚠ **「課題・タスクは Issue で管理する」「docs に書くだけでは管理されていない扱い」は [workflow.md](https://github.com/pooza/ginseng-style/blob/main/docs/workflow.md) が正本。**tomato 固有はこの 2 つ。

- **プロジェクト共有すべき知見** → `docs/` 配下の git 管理下のファイルに記載する。⚠ **メモリにだけ置かない**
- 🔴 **書く先を間違えない。**`CLAUDE.md` は**毎回読む必要があるもの**だけに絞る（自動ロードされる唯一のファイルなので、太らせると毎回のコストになる）。領域ごとの詳細は [monitoring.md](monitoring.md) / [acknowledgement.md](acknowledgement.md) / [sources.md](sources.md) / [daemon.md](daemon.md) / [sync スキル](../.claude/skills/sync/SKILL.md) へ。⚠ **どちらか迷うなら「この話を知らずに作業を始めると事故るか」で決める**
- **仕様が変わったら** → `MEMORY.md` だけでなく `docs/` 側も更新すること（進捗は GitHub の Issue / Milestone が正本）

## 関連リポジトリ

- [ginseng-core](https://github.com/pooza/ginseng-core) — 基盤ライブラリ（branch: main）
- [ginseng-fediverse](https://github.com/pooza/ginseng-fediverse) — Fediverse 対応
- [ginseng-youtube](https://github.com/pooza/ginseng-youtube) — YouTube 対応
- [ginseng-piefed](https://github.com/pooza/ginseng-piefed) — PieFed 対応
- [mulukhiya-toot-proxy](https://github.com/pooza/mulukhiya-toot-proxy) — 姉妹プロジェクト（構成が類似）
- [google-news-rss-cleaner](https://github.com/pooza/google-news-rss-cleaner) — Google News redirect URL 解決ツール（scylla 上で systemd 稼働、Node.js + Playwright）。tomato-shrieker の管理対象に含む
- [chubo2](https://github.com/pooza/chubo2) — itamae ベースの構成管理。インフラ課題の issue 管理先
