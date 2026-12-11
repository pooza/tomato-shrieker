---
name: release-validation
description: リリース前の手動検証。開発環境でテスト用ソースを使い、各 Source / Shrieker の fetch・PieFed への実投稿・稼働中の reload を確かめる。ユーザーが「リリース前検証をしましょう」などと明示したときだけ使う。
disable-model-invocation: true
---

# リリース前検証手順

⚠ **この手順の正本はこのファイル**（#1577 で `docs/release-validation.md` から移した）。テンプレートは `sources/`、コマンドは `scripts/` に同梱してあり、**リポジトリのルートから `.claude/skills/release-validation/scripts/<名前>` で実行する**。
⚠ **外へ書く step を含む**（PieFed のテストコミュニティへの実投稿）ので明示呼び出しに限ってある（[ginseng-style の docs/skills.md](https://github.com/pooza/ginseng-style/blob/main/docs/skills.md)）。

RC や正式版リリース前に、開発環境で各 Source / Shrieker が動くことを手動検証する手順。CI のテストスイートでは捕まえきれない統合上のリグレッション（外部 API・gem 連携・設定読込）を発見する目的で実施する。

実例: 4.0.0 RC1 → RC2 では、本手順により PieFed 投稿の常時 NameError を発見した（`PiefedShrieker#exec` の `config` 参照が `include Package` 外しの影響で未定義になっていた）。

## 前提

- ローカルに `bundle install` 済みで `bin/shrieker` が動くこと
- Google News Cleaner (`http://scylla.b-shock.local:3000/clean`) に到達できること（GoogleNewsSource の検証時のみ）
- ステージングの dev25 / dev27 に ssh できること（`test-mastodon` / `test-misskey` / `test-webhook` の宛先を取ってくる・#1481）
- PieFed テストコミュニティ (`pf.korako.me/c/local_test`, community_id 82) に投稿可能なアカウント情報。疎通を確認したアカウントはメモリにある（`user_id` にメールアドレスをそのまま書ける）。⚠ **パスワードはリポジトリにも本番にも無い。**`config/sources/test-google-news-piefed.yaml` はローカルにしか存在せず（`config/sources/.gitignore` が `*`）、本番の `config/local.yaml` にも piefed の項目は無い

- ⚠ **手元に `config/local.yaml` は無い**（`.gitignore`）。`bin/shrieker` は無くても動くが、`rake config:lint` は `crypt.password` で NG になり、4.20.0 から Scheduler（daemon・`rake test`）も `crypt.password` が要る（digest の鍵・#1761）。少なくとも `config/local_sample.yaml` を写して置く。🔴 **`config/local.yaml` に書く設定を足した版は、実物を置いて確かめる**（4.19.0 の `/source_defaults` は、テストは緑なのに実物では効いていなかった）。終わったら消す

## テスト用ソースの配置

`config/sources/` は `.gitignore` で `*` 除外されているため、テスト用 YAML は commit されない。手元にだけ配置する。

同梱のテンプレートを `config/sources/test-*.yaml` として置き、`bin/shrieker source list` で全 ID が認識されることを確認する。

```sh
.claude/skills/release-validation/scripts/install_sources.sh
```

続けて、ステージング宛ての 3 本（`test-mastodon` / `test-misskey` / `test-webhook`）のトークンと webhook URL を、ステージングから取ってきて埋める。値は画面に出ない。埋め済みのファイルは触らない。

```sh
.claude/skills/release-validation/scripts/staging_dests.sh
```

⚠ **既にあるファイルは上書きしない。**`test-google-news-piefed.yaml` はテンプレートの `user_id` と `password` が置き換え前のままなので、**新しく置いたときだけ**手でテストアカウントの値を入れる（アカウントはメモリにある）。

⚠ **宛先を持つ 4 本（`test-google-news-piefed` とステージング宛ての 3 本）以外は `bin/shrieker source validate` が NG を返す。これは想定どおりで、検証手順上は正常。**4.5.0 (#1473) でスキーマに「有効なソースは `dest` に配信先を 1 つ以上持つ」を入れたため、意図的に投稿先を持たないこれらのテンプレートは契約違反になる。⚠ **検証を邪魔しないよう `source validate` はチェックリストに入れていない**が、他の目的で流したときに新規の不具合と誤読しないこと。⚠ 取得系のテンプレートに宛先を足さないのは、検証で daemon を立てたときに定期で投稿させないため（#1481）。

| テンプレート | 対象 | 備考 |
| --- | --- | --- |
| [test-ical-schedule.yaml](sources/test-ical-schedule.yaml) | IcalendarSource (cron + days) |  |
| [test-ical-remind.yaml](sources/test-ical-remind.yaml) | IcalendarSource (remind) |  |
| [test-ical-command.yaml](sources/test-ical-command.yaml) | IcalendarSource（コマンドの出力・#1691） | `test/fixtures/command.ics` を今日の日付で出す。`fetch` に「コマンド由来の予定（今日）」が 1 件出れば、コマンドの実行・パース・日付の判定が通っている |
| [test-youtube-channel.yaml](sources/test-youtube-channel.yaml) | YouTubeChannelSource (URL 指定) |  |
| [test-youtube-keyword.yaml](sources/test-youtube-keyword.yaml) | YouTubeChannelSource (ID + keyword フィルタ) |  |
| [test-github.yaml](sources/test-github.yaml) | GitHubRepositorySource |  |
| [test-text.yaml](sources/test-text.yaml) | TextSource |  |
| [test-google-news-cleaner.yaml](sources/test-google-news-cleaner.yaml) | GoogleNewsSource + cleaner（認証不要） | PieFed の認証情報が無くても cleaner 連携だけは検証できる。`dest` に投稿先を持たないので `fetch` しか通らないが、チェックリストの「実 publisher URL が取れている」はこれで満たせる。 |
| [test-google-news-piefed.yaml](sources/test-google-news-piefed.yaml) | GoogleNewsSource + cleaner + PieFed | PieFed 投稿の経路を実投稿で検証するための唯一のソース。`dest.piefed` を持つ。 |
| [test-mastodon.yaml](sources/test-mastodon.yaml) | TextSource → MastodonShrieker（直接投稿） | st2.precure.ml（dev25）の `@tomato_test_bot`。#1481 |
| [test-misskey.yaml](sources/test-misskey.yaml) | TextSource → MisskeyShrieker（直接投稿） | st2.misskey.delmulin.com（dev27）の `@tomato_test`。#1481 |
| [test-webhook.yaml](sources/test-webhook.yaml) | TextSource → WebhookShrieker（モロヘイヤ経由） | dev25 のモロヘイヤ。本番の全ソースと同じ経路。#1481 |

## 検証コマンド

### 1. 全ソース認識確認

```sh
bundle exec bin/shrieker source list
```

すべての `test-*` ID が出力されることを確認する。

### 2. dry-run (FeedSource 系・IcalendarSource)

`source fetch` は upstream を取得して summary を出すだけで、Shrieker（投稿先）は呼ばない。

```sh
.claude/skills/release-validation/scripts/fetch_all.sh
```

⚠ YouTube の 2 本は毎日の 404 の窓（昼前後）に当たると `Invalid feed` で落ちる。`failed to load command` と出ても追随の不具合と読まず、時間を置いて取り直す。

各ソースで `entries:` が取得できていればパス。`test-google-news-cleaner` / `test-google-news-piefed` の entry URL が Google News のリダイレクト URL ではなく実 publisher URL になっていれば cleaner 連携も動いている。

### 3. TextSource のスモークテスト

`source fetch` は TextSource 系で `source does not support fetch` を返すのが正常（取得元なし）。

### 4. PieFed 実投稿テスト

PieFed のテストコミュニティに実際に投稿する。Shrieker の動作は dry-run できないため、これだけは実投稿が必要。

```sh
bundle exec bin/shrieker source clear test-google-news-piefed   # 過去の Entry を消す
bundle exec bin/shrieker source shriek test-google-news-piefed  # 最新 1 件を投稿
```

PieFed 側 (https://pf.korako.me/c/local_test) で投稿が増えていることを確認する。あるいは API で確認:

```sh
curl -sS "https://pf.korako.me/api/alpha/post/list?community_id=82&sort=New&limit=3" | jq '.posts[].post | {published, title, url}'
```

注: `bin/shrieker source shriek` は初回（DB に Entry 履歴なし）のみ「最新 1 件のみ投稿」、2 回目以降は新規 entry を全て投稿する。連投したくない場合は事前に `clear` する。

### 4a. Mastodon / Misskey の直接投稿とモロヘイヤ経由（ステージング・#1481）

🔴 **運用者は Webhook（モロヘイヤ経由）しか使っていないが、Mastodon / Misskey の API へ直接投稿している外部ユーザーがいる**（docs/CLAUDE.md「投稿先ごとのテスト厚みの非対称」）。直接経路はここでしか実際に通らない。⚠ 宛先はステージング＝誤投稿しても構わない場所。

```sh
for id in test-mastodon test-misskey test-webhook; do bundle exec bin/shrieker source shriek $id; done
```

- Misskey は公開 API で確かめられる: `curl -s -X POST -H 'Content-Type: application/json' -d '{"username":"tomato_test"}' https://st2.misskey.delmulin.com/api/users/show`（`notesCount` が増える）
- ⚠ **ステージングの Mastodon は限定連合モードで、未認証では読めない。**dev25 で `Account.find_local('tomato_test_bot').statuses` を `bin/rails runner -` で見る（`application` がモロヘイヤ経由・直接投稿とも `mulukhiya-toot-proxy` なのは、トークンがモロヘイヤのアプリのものだから）
- アカウント: Mastodon は chubo2 の `tools/bot-webhook/create.rb dev25 <定義>` で作った（トークン ID と webhook URL は dev25 の `~mastodon/bot-webhook/tomato_test_bot/`）。Misskey は dev27 の管理者のトークンで `POST /api/admin/accounts/create` して、`~misskey/misskey_accounts.txt`（0600）に `tomato_test` の行を足した（2026-10-25）

### 5. ハッシュタグ無毒化の新旧差分（ginseng-fediverse のタグ判定が動いたリリースのみ）

🔴 **`sanitize_status` の境界が変わるリリースでは、配信済みエントリを新旧の実装に通して差分を取る。**⚠⚠ **テストは通るのに、投稿先に出る文字列だけが変わる**ので自動では捕まらない（4.11.0 では `rake test` 371 tests が全部緑のまま 15 ソースの本文が変わった）。

#### 手順

```sh
.claude/skills/release-validation/scripts/sanitize_diff.sh v4.10.0   # 前リリースのタグ
```

配信済みエントリの title / summary を新旧の `sanitize_status` に通し、`tmp/cache/sanitize-old.txt` / `tmp/cache/sanitize-new.txt` に書いて diff を出す。

🔴 **旧版は `-I` で読む。**⚠⚠ **`git checkout v<前> -- Gemfile.lock && bundle install` は失敗する**（`Could not find ginseng-core-1.23.5 ... at main@d53a18b`）。git ソースの gem は **lock の version 行が実体とずれている**ことがあり、bundler が materialize できない。⚠ **bundler のチェックアウトはリビジョンごとに残る**ので、スクリプトはそれを直接読ませる（無ければ `tmp/cache/` へ clone する）。

#### 読み方

差分が出たら、**直る側と新しく無毒化される側のどちらか**を 1 件ずつ投稿先で実視認する。4.11.0（`ginseng-fediverse` 1.8.31 → 3.1.0）の実績:

| 入力 | 旧 | 新 | |
|---|---|---|---|
| `Merge pull request #26 from …` | `# 26` | `#26` | ✅ 直った |
| `…のBE@RBRICKが登場！！` | `BE@ RBRICK` | `BE@RBRICK` | ✅ 直った |
| `＃shorts ＃ぷちきゅあ` | そのまま | `＃ shorts ＃ ぷちきゅあ` | 🔴 新しく無毒化 |

本番で配信中の 703 エントリでは **15 ソース**（直る側 11 / 新しく無毒化される側 2 ＝ `precure-petitcure` 系）で出力が変わった。

🔴 **無毒化を通るのは `FeedSource` 系と `IcalendarSource` だけ。**⚠⚠ `fedi_sanitize` は `Source` のメソッドだが、**呼んでいるのは `feed_source.rb:109`（`entry.title`）と `icalendar_source.rb:126-128`（`summary` / `description` / `location`）の 2 箇所だけ**で、**`TextSource` / `CommandSource` は通らない**。⚠ **`sanitize: fedi` を書いた TextSource で確かめようとしても何も起きない**（2026-09-21 に実際に踏んだ。投稿先に `＃ぷちきゅあ` がそのまま出て、無毒化が壊れたように見える）。

⚠ **`sanitize: html` のソース（本番 8 件）も通らない**（`sanitize_mode` が `:fedi` のときだけ）。

⚠ **投稿先で実視認するなら FeedSource を使う。**`test-youtube-channel` の定義に PieFed の `dest` と `keyword` を足した一時ソースを作ると、ハッシュタグを含むエントリだけを 1 件投稿できる。⚠ **一時ソースには PieFed のパスワードが入るので、確認したら消すこと。**

⚠ **PieFed のタグは投稿ページで見る (#1673)。**作成のあとに編集でタグを付けるので、投稿ページにタグのリンク（`/tag/<名前>`）が出ること、本文に `#tag` の文字が残っていないことを確かめる。`GET /api/alpha/post?id=<id>` の `post_view.post.tags` でも読める。⚠ **配列ではなくカンマ区切りの文字列**（`.tags[]` で読むと空に見える）。⚠ ログに warn `tags not attached` が出ていたら付いていない。

### 6. PieFed 認証単独テスト（Shriek 失敗時の切り分け用）

⚠ **`curl` や Python の urllib で `/api/alpha/user/login` を直接叩いて確かめようとしないこと。**Cloudflare が弾いて **HTTP 403 (error code 1010)** を返し、認証失敗と見分けが付かない。必ず下記のようにアプリの HTTP クライアント経由で確認する（2026-08-03 に踏んだ）。なお `/api/alpha/post/list` のような GET は `curl` でも通る。

⚠ **4.7.0 (#1514) から login は遅延する。**構築しただけでは `@jwt` は `absent` のままなので、**明示的に `login` を呼んでから見る**こと。

```sh
bundle exec ruby -Iapp/lib -rtomato_shrieker .claude/skills/release-validation/scripts/piefed_login.rb
```

JWT が `present` なら login 成功。`Ginseng::AuthError` が上がるなら認証情報が古い等の可能性。

## 稼働中の reload (#1459・4.8.0 以降)

🔴 **実機でしか確かめられない唯一の経路。**手元のテストは `Scheduler#reload` を直接叩くので、**シグナル・pid ファイル・ワーカースレッドを通る経路はテストでは通らない**。

🔴 **手元で daemon を起動して確かめる。本番でやらない。**下の項目には「壊れた定義を残したまま再起動して、起動が倒れることを見る」が含まれる＝本番でやると全ソースが止まる。4.10.0 では手元（miki）で実施した。

- 起動は `bundle exec bin/scheduler_daemon.rb start`（フォアグラウンドで動くので別端末かバックグラウンドで）、停止は `bundle exec bin/scheduler_daemon.rb stop`。監視面は `http://127.0.0.1:4567`、ログは `journalctl -t tomato-shrieker`
- ⚠ **先に `bin/shrieker source disable test-google-news-piefed` しておく。**`schedule` を持たないので既定の 5 分おきで走り、**daemon を動かしている間ずっと PieFed へ投稿する**。終わったら `enable` で戻す
- ⚠ **`next_run_at` は直近の run から計算する**ので、一度も走っていないソースでは null。位相は run_log の `executed_at`（`/status.json` の `last_run_at`）で見る

```sh
# 1. daemon が生きていること
cat tmp/pids/SchedulerDaemon.pid
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:4567/healthz

# 2. ソースを 1 件足して reload
bin/shrieker source add test-reload-probe   # ⚠ $EDITOR が開く。非対話で流すなら config/sources/test-reload-probe.yaml を直接書く
bin/shrieker source reload --wait   # 4.17.0〜（#1529）。反映を待って added / removed / changed を出す

# 3. ログでも結果を見る（`--wait` が読む `/status.json` の `reload` と同じ回のはず）
journalctl -t tomato-shrieker --since -1min --no-pager | grep '"scheduler":"reload"'

# 4. 監視面に現れること
curl -s http://127.0.0.1:4567/status.json | jq -r '.sources[].id' | grep test-reload-probe

# 5. 消して reload し、消えること
bin/shrieker source delete test-reload-probe && bin/shrieker source reload   # ⚠ delete は確認の入力を待つ。非対話で流すなら rm config/sources/test-reload-probe.yaml
```

⚠⚠ **「reload requested」は成功の証拠ではない。**`--wait` なしなら必ず 3 と 4 で結果を確かめること。
- [ ] `source reload --wait` が `added: test-reload-probe` と `reloaded at …` を出して 0 で終わる。壊れた YAML を置いて HUP を直接送った後の `/status.json` の `reload.error` に例外のクラス名が出る（#1529）

- [ ] 追加が反映される（`added` にソース ID が出る）
- [ ] 削除が反映される（`removed` にソース ID が出る）
- [ ] **無変更のソースが貼り替わっていない**（`every` の位相がリセットされていない ＝ reload を挟んでも、5 分おきのソースが**起動時刻から数えた時刻**に発火する）
- [ ] **壊れた定義を 1 件置くと、`source reload` が HUP を送らずに exit 1 で拒否する**（#1570）。⚠ 壊し方は 3 通りとも確かめる: cron（`cron: 'not a cron'`）／判別キーの typo（`source: {feeed: ...}`）／頻度 0（`every: 0s`）。拒否メッセージに ID が出ること
- [ ] **同じ定義に `disable: true` を足すと `source reload` が通る**（逃げ道。unmatched でも効くこと）
- [ ] **壊れた定義を置いたまま HUP を直接送っても、他のソースが止まらない**（daemon 側の fail safe）。⚠⚠ **`source reload` は上のとおり拒否するので、ここは `kill -HUP "$(cat tmp/pids/SchedulerDaemon.pid)"` で送る。**ログの `failed`（cron）/ `unmatched`（判別キー）に ID が出て、古いジョブが残ること
  - ⚠ **先に妥当な定義へ戻して `source reload` し、ジョブを立て直してから壊す。**直前の `disable: true` の reload でジョブは消えているので、そのまま HUP を送っても「残るべき古いジョブ」が無く、fail safe を確かめたことにならない
- [ ] ⚠ **その壊れた定義を残したまま daemon を再起動すると、起動が倒れる**（fail closed）。⚠ **4.11.0（ginseng-core 1.24.0）から、倒れた後に pid ファイルは残らない。**代わりに **理由が syslog に 1 行出る**（`{"daemon":"SchedulerDaemon","message":"not started","reason":"start failed","error":"Ginseng::ConfigError","detail":"failed to register: <id>"}`）。⚠ **4.10.0 までは pid が残り、理由はどこにも出なかった**（`bin/scheduler_daemon.rb` が stderr を `/dev/null` へ付け替えているため）。直して `start` すれば通るのは従来どおり。⚠ **確かめたら必ず直してから再起動すること**（`Restart=always` なので直すまで再起動ループが続く。**2026-09-05 に本番で実際に起きた**: cron の `*` がシェルの glob で展開されて 338 文字になり、7 回の再起動・約 50 秒すべてのソースが停止した）
  - ⚠ **ここまで（fail closed の再起動 → 定義を直す）を済ませてから次へ進む。**壊れた定義を置いたままだと、以後の `source reload` は仕様どおり全部拒否される＝別の reload を先に挟むと、反映されないまま待ち続ける
- [ ] `source reload` の後に **HUP をもう一度送っても効く**（ワーカースレッドが生きている）

## チェックリスト

- [ ] `source list` で全 test-* が出る
- [ ] FeedSource (matrix-* 等)・IcalendarSource・YouTubeChannelSource・GitHubRepositorySource・GoogleNewsSource の `fetch` が成功
- [ ] cleaner 経由 (test-google-news-piefed) で実 publisher URL が取れている
- [ ] PieFed テストコミュニティに実投稿が反映される
- [ ] ステージングに Mastodon 直接・Misskey 直接・モロヘイヤ経由の 3 件が反映される（上記 4a・#1481）
- [ ] 稼働中の reload（上記の 8 項目・#1459）
- [ ] ⚠ **PieFed の実投稿は、タグ以外も見る (#1673)。**投稿ページにタグのリンクが出る／本文に `#tag` の文字が残っていない／タイトル・本文・URL・サムネイルが作成時のまま／「編集済み」と出る（仕様）／ログに `tags not attached` が無い
- [ ] ⚠ **監視の新しい判定を 1 回ずつ通す（4.15.0）。**reload の節の `test-reload-probe` を足した直後に `curl -s http://127.0.0.1:4567/healthz/source/test-reload-probe` が 200 `OK (awaiting first run, due by …)`（#1560）／定義の判別キーを打ち間違えて（`feed` → `feeed`）HUP を直接送ると 503 `no source class matched`・`/status.json` に `class: null` の行（#1605。⚠ `source reload` は拒否するので `kill -HUP` で）／`/status.json` の行に `acknowledged_at`・`lost_entries`・`entry_stage`・`first_run_deadline` があり、`silence_acknowledged_at` が無い（#1567）
- [ ] ⚠ **`/status.json` の所要時間を測る（#1472）。**予算は 900ms（4.17.0 の本番は 0.26〜0.28 秒）。`curl -s -o /dev/null -w '%{time_total}\n' http://127.0.0.1:4567/status.json` を 3 回
- [ ] ⚠ **`ginseng-fediverse` のタグ判定が動いたリリースでは、配信済みエントリの新旧差分を取る**（上記 5）。差分が出たら**全角 ＃ 系（`precure-petitcure`）と `#NNN` 系（GitHub releases）の投稿本文**を投稿先で実視認する
- [ ] ⚠ **`partial` / `undelivered` を意図的に起こして 503 の本文を確かめる。**本番の run_log には `partial` も `undelivered` も無く、`shrieker_errors` も 2026-10-05 の 1 件（宛先が 1 つだけのソースの error）しか無い（2026-12-12 実測）ので、#1506 / #1507 で直した `partial` の経路は**実データでは一度も通っていない**。ステージング宛ソースの宛先を 1 つ壊して起こすこと。📌 4.10.0 では `test-google-news-piefed.yaml` を写した一時ソースに届かない webhook（`https://example.test/...`）を足し、数分後の cron で 1 回だけ daemon に走らせた＝ PieFed へ 1 件・webhook は失敗で `partial` / `undelivered: true` の 503 になる。⚠ run_log は daemon 経由の実行でしか書かれない（`source shriek` では書かれない）
  - 🔴 **一時ソースの ID を使い回すなら、発火の前に `bin/shrieker source clear <id>` する。**⚠⚠ **Entry が残ったまま走らせると「新着を全部投稿」になる**（最新 1 件だけなのは初回だけ）
  - ⚠ **`source clear` が消すのは Entry だけで、run_log は残る。**`/status.json` の `last_run_at` が前回の値で返るので「もう走った」と読み違える＝**発火の前に `last_run_at` を控え、それより新しくなったことで走ったと判断する**（または ID を新しくする）

## 後始末

- **テスト用 `config/sources/test-*.yaml` は消さずに残す**（手順を毎回作り直すと安定しないため）。`config/sources/.gitignore` が `*` なので commit はされない
- ⚠ ステージング宛ての 3 本はトークン・webhook URL が平文で入る（0600）。正本はステージング側なので、別の端末では `staging_dests.sh` で埋め直せる
- ⚠ **`test-google-news-piefed.yaml` にはパスワードが平文で入る。**この端末にしか無い＝**他の端末で検証するときは作り直しになる**ことを織り込んでおく（リポジトリにも本番にも置いていない）
- 検証で蓄積された `tmp/db/db.sqlite3` の Entry レコードはそのまま残しても問題ないが、繰り返し検証する場合は `bin/shrieker source clear <id>` で消す

## 関連

- [release スキル](../release/SKILL.md) — リリース手順の全体（本手順はその 3.）
- [docs/archive/v4-plan.md](../../../docs/archive/v4-plan.md) — 4.0 系のリリース計画
