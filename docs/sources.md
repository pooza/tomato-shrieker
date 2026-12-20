# ソース定義 YAML リファレンス

⚠ **`config/sources/*.yaml` の正本。**⚠⚠ **実体は gitignore されていて oscura にしか無い。**

🔴 **キーの正本は [`config/schema/source.yaml`](../config/schema/source.yaml)。**このファイルは読み方の説明で、食い違ったらスキーマが正しい（`bin/shrieker source validate` が見るのもスキーマ）。⚠ `config/schema/base.yaml`（`rake config:lint` が見る）は**ソース定義を見ない**。`source.yaml` を参照も複製もしておらず、`sources` は「オブジェクトの配列」としか書いていない（json-schema gem が YAML ファイルへの `$ref` を解決できないため）。ソースのキーを足すなら `source.yaml` へ。⚠ ＝ `config/local.yaml` の `sources:` に書いた定義は、`rake config:lint` でも `source validate`（`config/sources/` のファイルだけを見る）でも検査されない。

各ソースは `config/sources/<id>.yaml` に **1 ファイル 1 ソース**で定義する。**ファイル名が id になる**ので、ファイルの中に `id` は書かない。起動時と `source reload` のときにディレクトリ内の `*.yaml` / `*.yml` を読み込む。

基本構造:

```yaml
# config/sources/blog.yaml（id は blog）
source:
  # ソース固有の設定（種別はここのキーで決まる）
schedule:
  every: 1h             # every / cron / at のいずれか。省略時は種別ごとの既定
dest:
  # 投稿先固有の設定（有効なソースは 1 つ以上必須）
  tags:                 # ハッシュタグ（先頭の # を除いた文字列の配列）
    - tag1
  template: default     # ERB テンプレート名（views/ 配下）
```

⚠ トップレベルに書けるのは `source` / `dest` / `schedule` / `monitor` / `keep` / `disable` / `test` だけ（`additionalProperties: false`）。旧形式の `sources:` 配列は `config/local.yaml` でだけ読める（そこでは `id` を書く）。

## Source 設定項目

| Source | 主要キー | 備考 |
|--------|----------|------|
| TextSource | `/source/text` | 定型文 |
| CommandSource | `/source/command` | 文字列（sh経由）または配列（shellescape）。`/source/dir`, `/source/env`, `/source/delimiter`（デフォルト `=====`）, `/source/timeout`（締切・下記） |
| FeedSource | `/source/feed`（`/source/url` でも可） | `/keep/years`（エントリを覚えておく年数・既定 3）、`/dest/prefix`、`/dest/account/bot` |
| GoogleNewsSource | `/source/news/phrase` | FeedSource の設定項目も利用可。`/source/news/dedupe`（デフォルト true・タイトルの 2-gram の類似度 0.4 以上を 48 時間以内の投稿済み**と同じ run の先の候補**の両方と比べて落とす。同じ run どうしを比べるのは 4.22.0 から＝ #1820）。⚠ **`/source/feed` にクリーナーの URL を直に書いた定義は `FeedSource` になり、この判定は効かない**（判別キーが `/source/news/phrase` のときだけ）。`/google/news/cleaner/url` を application.yaml に設定すると [google-news-rss-cleaner](https://github.com/pooza/google-news-rss-cleaner) 経由で実記事 URL に解決し、Google News が古記事に付ける fresh pubDate 問題も併せて回避する。ソースごとの `/source/news/cleaner/url` で別の cleaner を指せるが、⚠ **ソース単位で cleaner を外す手段は無い**（`null` を書いても application.yaml の値に倒れる・#1806） |
| IcalendarSource | `/source/ical`（`/source/calendar` でも可） | iCalendar (.ics) の URL、またはコマンド（`/source/ical/command`・下記）。`/source/days`（何日前から出すか・既定 3・0 は当日だけ・負の値は schema で弾く）、`/source/keyword` / `/source/negative_keyword`、`/source/google` |
| YouTubeChannelSource | `/source/youtube/channel/id`（`/source/youtube/channel/url` でも可） | FeedSource の設定項目も利用可（`/source/keyword` など） |
| GitHubRepositorySource | `/source/github/repository`（`/source/github/repos` でも可） | `owner/name` の形。`/source/github/timeline`（`releases` / `commits`） |

🔴 **CommandSource に資格情報を渡すなら `/source/env` に書く (#1623)。**`/source/env` の値は、キー名を見ずに全部がログ（`"command":` / `"env":`）と失敗時の例外メッセージから伏せられる。宛先の資格情報（`/dest/hooks` の URL・`/dest/mastodon/token` など）も同じく伏せる。⚠ **`/source/command` の中に直接書いた資格情報は、上のどれとも一致しなければ伏せられない**（webhook URL や Uptime Kuma の push URL はトークンがパスに入るので、上流のキー名・URL のマスクでも拾えない）。⚠ env の値は 8 文字未満なら伏せない（`DEBUG: '1'` まで伏せると、ログの同じ文字が全部 `[FILTERED]` になって読めなくなる）。宛先の資格情報は短くても伏せ、暗号化して書いたものは復号した値も伏せる (#1670)。⚠⚠ **伏せる形は決まっている (#1670)。**書いたとおりの形・シェルエスケープした形に加え、URL ならパス＋クエリ・クエリを落とした URL・パス・最後のパスセグメント（いずれも 8 文字以上）、それぞれの JSON の `\/` エスケープ・HTML エスケープ、値全体の URL エンコード。**Base64・途中で折り返された値・改行で分かれた値は伏せられない。**`exec` 自体が上げる例外（存在しないコマンドのパスなど）のメッセージも伏せる。

## コマンドの出力を iCalendar として読む（IcalendarSource・#1691）

`/source/ical` に URL ではなくコマンドを書くと、その標準出力を iCalendar として読む。事前告知（`/source/days` 日前から当日まで毎日）・テンプレート（`views/calendar.erb`）・リマインド・監視は URL のときと同じ。

予定の告知でない記念日（命日など）は `dest.template: anniversary` で `views/anniversary.erb` を使う。「❗️本日❗️」などの見出しを付けず「4月9日は、〈題名〉。」＋説明の形で出す（#1707）。

```yaml
source:
  ical:
    command:            # 配列（argv）または文字列（sh -c）。CommandSource の /source/command と同じ
      - bin/anniv.rb
      - --ics
      - numbering_title
    dir: /path/to/dqdai-anniv
    # env:              # 資格情報はここへ（値はログと例外メッセージから伏せる）
    # timeout: 10m      # 締切（既定 600 秒・下記）
  days: 3
dest:
  sanitize: html        # ⚠ 既定（fedi）は本文の `#タグ` を `# タグ` に崩す
  hooks:
    - https://...
```

- 🔴 **`dir` / `env` / `timeout` は `/source/ical` の下に書く。**`/source/dir` / `/source/env` / `/source/timeout` は CommandSource のもので、こちらでは読まない。⚠ `/source/command` を一緒に書くと CommandSource も立つ（1 つの定義から 2 つのソース）
- コマンドの組み立て（bundler・`BUNDLE_GEMFILE`・伏せ字・`bundle …` で始まるときの `bundle install`）は CommandSource と共有している（`CommandRunner`）。上の資格情報の注意もそのまま当てはまる。⚠ `bundle install` が走るのは `command` を**配列**で書いたときだけ（文字列は `sh -c` に包まれる。CommandSource も同じ）
- 🔴 **空を正常として扱うので、「何も返さなくなった」コマンドは緑のまま。**取得先が空の一覧を返す・例外を握って 0 で終わる、といった壊れ方は error にならない。拾えるのは `/monitor/silence_tolerance`（無配信の許容期間）だけなので、**予定の間隔より少し長い値を必ず付ける**
- ⚠ **`/schedule/remind/enable` を `true` にすると、コマンドが `/schedule/remind/minutes` 分ごとにも走る**（5 分なら 1 日 288 回）。`bin/shrieker source fetch` でも走る。副作用のあるコマンド・重いコマンドを書かない
- ⚠ **実行する時刻は `/schedule/cron` で書く。**IcalendarSource は既定の cron（`0 0 * * *`）を持ち、`/schedule/every` より優先する（URL のときも同じ）
- 締切は下の「CommandSource」の `/source/timeout` と同じ（こちらは `/source/ical/timeout`）
- **空の出力は「該当なし」で正常**（予定 0 件の `VCALENDAR` と同じ）。🔴 **空でないのに iCalendar として読めない出力は error**（取得段の失敗）。コマンドが非 0 で終わったときも同じ
- ⚠ **本文のハッシュタグを生かすなら `/dest/sanitize` を `html` にする。**既定の `fedi` は、投稿先に再解釈させないために `#` / `@` の後ろへ空白を入れる。本番の予定のソース（`delmulin-numbering-title` など）はどれも `html`
- 🔴 **出力は `END:VCALENDAR` で終わること**（4.22.0・#1781）。終わっていなければ途中で切れたとみなして取得段の error にする（パーサは読めたところまでの予定を返すので、黙って欠ける）。カレンダーの後ろに別の行を stdout へ書かない（ログは stderr へ）。空の出力は従来どおり「予定なし」の success
- ⚠ コマンドは「今日のぶん」ではなく**先の予定まで**返すこと（`days` 日前から拾うため）。年をまたぐので、来年のぶんも要る
- ⚠ 終日の予定に `DTEND` を書くなら注意。iCalendar の規格では終了日は「翌日」だが、1 日戻すのは Google カレンダーのとき（`/source/google`）だけ。書かなければ開始日と同じ日になる

## 種別ごとの既定値（`/source_defaults`・#1559）

**同じ種別のソースに同じ方針を書くなら、`config/local.yaml` の 1 か所に置ける。**ファイルごとに複製すると、ファイルを消したときに方針も消えるため。

```yaml
source_defaults:
  YouTubeChannelSource:
    monitor:
      error_streak_threshold: 28
  GitHubRepositorySource:
    monitor:
      tolerance: 10m
```

- **規則は「個別の定義にキーがあれば定義、無ければ既定」だけ。**キーごとに決まる（`/schedule/retry/times` だけ定義に書けば、`/schedule/retry/interval` は既定から来る）
- 書けるのは `/monitor/tolerance`・`/monitor/silence_tolerance`・`/monitor/error_streak_threshold`・`/schedule/retry/times`・`/schedule/retry/interval` だけ。⚠ `retry: {}` は既定にならない（`times` か `interval` を書く）。⚠ スケジュールや宛先は個別に書く
- 効くのは**完全に同じクラス**だけ（`FeedSource` に書いても `YouTubeChannelSource` には効かない）
- 定義に `null` を書くと、そのソースだけ既定を外せる（`monitor: {silence_tolerance: null}`・`schedule: {retry: null}`）
- 📌 **どのキーが既定から来たかは `/status.json` の `source_defaults` に出る。**「なぜこのソースはこの間隔なのか」はここで答える
- ⚠ `config/local.yaml` なので、変えたら再起動する（`source reload` は読み直さない）。⚠ 既定の変更は `digest` も変えるので、`pending_sources.sh` には該当の全ソースが `~` で出る
- `source validate` の WARN（`silence_tolerance` の未設定・しきい値への到達性）は、既定値を足した値で判定する（4.21.0・#1769。それまでは定義に書かれた値だけを見ていた）。⚠ `source validate` も `config/local.yaml` を読むので、既定を変えたら validate で確かめられる

## URL の検証（`source validate`・#1461）

スキーマの `format: uri`（`/source/feed`・`/source/url`・`/source/calendar`・`/source/ical`・`/source/news/url`・`/dest/hooks` など）は、**絶対 URI（スキーム必須）**を要求する。`example.com/feed` や空文字は NG。

- ⚠ **この判定は ginseng-core の側にある**（1.18.0）。絶対 URI かどうかは `format: uri` だけで見ている（`scheme://` の形は下の pattern）ので、効いていることは `SourceValidatorTest#test_invalid_uri_is_ng` で受けている
- 📌 **`scheme://` の形も要る（#1839）。**URL のキーには `format: uri` に加えて `pattern: '\A[A-Za-z][A-Za-z0-9+.-]*://'` を書いてある。`format: uri` だけでは、スキームの書き忘れ（`localhost:3000/clean` は `localhost` というスキームの絶対 URI）も、スラッシュの書き忘れ（`https:SECRET@host/x`）も通り、後者は userinfo がログのマスク（`scheme://` の形だけを見る）を素通りして平文で出る。スキーム自体は絞っていない（`webcal:` などを弾くため）。⚠ 先頭は `^` でなく `\A`（4.23.0 リリース前レビュー）。Ruby の `^` は行頭なので、`^` だと改行の後ろに正しい URL を足した値が通る。⚠ 指摘の行から値は落とす（`SourceValidator.readable`）。⚠ URL のキーを足すときは pattern も添える
- `source.news` は `phrase`（空文字・空白だけは NG）か `url` のどちらかが要る。どちらも無い定義は「どのクラスにもマッチしない」で NG になる

## キーワードフィルタ（FeedSource 系共通）

- `/source/keyword` — 含むエントリのみ対象（正規表現可）
- `/source/negative_keyword` — 含まないエントリのみ対象（正規表現可）
- ⚠ 正規表現として読めない値（`'('` など）は `source validate` が NG にする（4.22.0・#1781）。run のたびに `RegexpError` で落ちるため。`source reload` は起動を倒さないので拒否しない。IcalendarSource も同じ

## 取得の 404 の再送（FeedSource）

FeedSource 系は、取得元の **404 も再送する**（`HTTP#retry_not_found`・#1500。取得元が間欠的に 404 を返すことがあるため）。⚠ **効かせるのは取得の GET だけ。**全体で有効にすると、宛先への POST の恒久的な 404（#1455）まで再送してしまう。既定の `false` を崩さない。

## 実装に無いキー（FeedSource）

⚠ 以前ここにあった `/dest/multi_entries` / `/dest/limit` / `/dest/category` / `/source/title/unique` は実装に無い（書くと `source validate` が NG にする）。エントリを絞るなら `/source/keyword` / `/source/negative_keyword` を使う。

## Shrieker 設定項目

| Shrieker | 主要キー | 備考 |
|----------|----------|------|
| MastodonShrieker | `/dest/mastodon/url`, `/dest/mastodon/token` | 権限: `write:statuses`（画像は `write:media`）。`/dest/visibility` |
| MisskeyShrieker | `/dest/misskey/url`, `/dest/misskey/token` | 権限: `write:notes`（画像は `write:drive`） |
| WebhookShrieker | `/dest/hooks` | Slack Incoming Webhooks 互換の宛先の配列（Discord は末尾に `/slack`）。URL 文字列のほかオブジェクト形式も可 → [Webhook 宛先の指定形式](#webhook-宛先の指定形式) |
| LineShrieker | `/dest/line/user_id`, `/dest/line/token` | チャンネルアクセストークン（長期） |
| PieFedShrieker | `/dest/piefed/host`, `/dest/piefed/user_id`, `/dest/piefed/password`, `/dest/piefed/community_id` | `host` は**ホスト名だけ**（接続先は常に `https://<host>`。スキーム・ポート・パスを書くと `source validate` が NG にする）。⚠ 国際化ドメインは **punycode（`xn--…`）で書く**（スキーマが ASCII だけを受ける・#1704）。`community_id` は整数。`/dest/piefed/template`。API の版は `config/local.yaml` の `/piefed/api/version`（デフォルト alpha）。宛先ごとに変えるなら `/dest/piefed/api_version` |
| NostrShrieker | `/dest/nostr/private_key` | nsec 形式対応。リレーは `/dest/nostr/relays`（ソース単位）、無ければ `/nostr/relays`（application.yaml）。ソース単位のものは `ws://` / `wss://` だけ（4.24.0。全体の側は検査しない） |

🔴 **宛先はリダイレクトを追わない（4.14.0・ginseng-core 2.0.0）。宛先の URL は `https://` の最終オリジンで書く。**宛先が 3xx を返すと、その配信は `Ginseng::GatewayError: Bad response 301`（など）で失敗する。これまでは 301 / 302 を追って GET に化け、本文が落ちたまま「成功」と数えていた。⚠ `bin/shrieker source validate` は `/dest/hooks`・`/dest/mastodon/url`・`/dest/misskey/url` が `http://` のとき WARN を出す（`disable: true` の定義には出さない）。読み方は [monitoring.md](monitoring.md#bad-response-3xx-の読み方)。

🔴 **PieFed 宛のタグ（`/dest/tags`・エントリのタグ）は、作成した投稿を編集して付ける（4.15.0・#1673）。**本文にもタイトルにも `#tag` は並べない。

- PieFed の投稿の作成（`POST /api/alpha/post`）はタグを受け取らず、**本文の `#tag` も拾わない**（ただの文字になる。4.14.0 の実投稿で確認）。受け取るのは編集（`PUT /api/alpha/post`）の `tags`（カンマ区切り・`#` なし）だけ。本家の 1.6.0 から変わっていない
- ＝ **1 件の投稿で要求が 2 本**（作成 → 編集）。⚠ 編集は連合へも流れる。タグの無いソースでは編集を出さない
- ⚠ **タグが付かなくても投稿は成功として数える**（もう出ているので、失敗にすると再実行で二重になる）。ログに warn `tags not attached`（`source` / `post_id` / `error`）が残る
- フレア（コミュニティごとに定義するラベル）は別物で、扱っていない
- ⚠ **投稿は出た直後から「編集済み」になる**（PieFed は編集で `edited_at` を必ず立てる）。作成と編集は別々に連合へ流れる
- ⚠ **タグの出どころはテンプレートに合わせる**: フィードのエントリは自分のタグ、本文を持つもの（テキスト・コマンド）はソースのタグ＋リモートのタグ付け、予定はソースのタグだけ
- 経緯: 4.13.0 までは同じソースの他の宛先しだい（単独ならタグなし・Mastodon / Misskey と併用なら本文とタイトルの両方・LINE と併用ならタグなし）。4.14.0（#1484）で「本文にだけ付ける」に揃えたが、PieFed 側でタグとして扱われなかった

### 本文の無毒化（`/dest/sanitize`）

投稿先に `#タグ` やメンションとして再解釈させないよう、本文（フィードのタイトル・予定の題名と本文と場所）の `#` / `@` の後ろへ空白を入れる。⚠ **ソースの単位で掛かり、宛先ごとには分かれない。**

| 値 | 区切る位置 | 使いどころ |
|----|-----------|-----------|
| `fedi`（既定） | Misskey（mfm-js）がリンク化する位置。投稿先を決めない口なので広めに当たる（`曲名#featuring` も `曲名# featuring` になる） | 宛先に Misskey が混ざる・分からない |
| `mastodon`（4.21.0・#1775） | Mastodon がリンク化する位置だけ（ginseng-fediverse 7.1.0）。`曲名#featuring` を崩さず、`https://foo/-@alice` の `@alice` への通知を止める | **宛先に Misskey が混ざらない**（Mastodon だけ・モロヘイヤ経由の Mastodon を含む。PieFed・LINE などリンク化しない宛先が混ざるのは構わない） |
| `html` | 区切らない（HTML を剥がすだけ） | 本文のハッシュタグを生かしたい（予定のソースなど） |

- ⚠ **`mastodon` を Misskey の宛先が混ざるソースに使わない。**Misskey がリンク化するのに Mastodon はしない位置（`曲名#featuring` など）が素通りし、Misskey でタグやメンションになる
- ⚠ Webhook の先（モロヘイヤ）が Mastodon か Misskey かは定義からは分からない。書くときに宛先のサーバーを確かめる
- 🔴 **区切りは必ず最後の段に置く（4.22.0・#1805）。**区切った後で HTML を剥がし直すと、二重にエンコードした実体参照（`&amp;amp;#64;`）が区切りの後で `@` に戻る。4.21.0 までは `EntryParser#parse` がタイトルをもう一度 `.sanitize` していて、配信元がボットに任意のメンション・タグを付けさせられた。切り替えの時点で本番のフィードに載っていたタイトル 887 件は、新旧で差が 0 件（＝再投稿は起きない）
- 🔴 **Webhook 宛ては、エントリの中の `<!channel>` / `<!group>` / `<!here>` / `<!everyone>` / `<!subteam^…>`（Slack の全員・グループ宛ての通知）を `< !channel>` に区切る（4.24.0・#1845）。**3 つの値のどれでも、二重エンコードから `<!channel>` に戻っていた。`/dest/sanitize` とは別に `WebhookShrieker` が常に掛ける（本文も含む）。⚠ 運用者が定型文（`/source/text`）やコマンドの出力に書いたものは意図なので残す。⚠ 個人宛て（`<@U123>`）は区切らない
- ⚠ **フィードの本文（summary）は区切らない。**HTML を剥がすだけなので、`template: summary` / `summary_with_title` のソースでは、本文に書かれた `@user@host` / `#tag` がそのまま投稿先でメンション・タグになる。信用できない配信元の本文を流すなら `template: title` にする（2026-11 時点で本番の直近 60 日の本文にメンションの形は 0 件）
- 📌 **本番は 2026-11-15（4.21.0 のデプロイ後）に、Mastodon 宛ての 50 本を `mastodon` へ切り替えた（#1792）。**除外したのは Misskey 宛ての `lovelink` と `html` の 10 本。切り替え前の定義の控えは本番の `tmp/sources.bak-202611151440`。⚠ **切り替えの後で `#` / `@` まわりの見た目や重複投稿がおかしくなったら、まず #1792 を読む**（タイトルが変わると一意索引をすり抜けて再投稿される条件・Misskey 混在の見分け方を書いてある）

### Webhook 宛先の指定形式

`/dest/hooks` の各要素は **URL 文字列**か**オブジェクト**のどちらでもよい。オブジェクト形式は [matrix-webhook](https://github.com/tsunagal/matrix-webhook) 宛に送信先ルームを指定するためのもの。

```yaml
dest:
  hooks:
    - https://example.com/hook          # 従来どおりの URL 指定
    - url: https://example.com/webhook  # matrix-webhook 宛
      type: tsunagal
      channel: '#alerts:example.com'    # ルームエイリアス
    - url: https://example.com/webhook
      type: tsunagal
      room_id: '!AbCdEf:example.com'    # ルーム ID（channel との択一）
```

| キー | 必須 | 内容 |
|------|------|------|
| `url` | 必須 | 送信先 Webhook URL |
| `type` | 任意 | 宛先の種別。`tsunagal` のみ。省略すると Slack 互換の素の Webhook 扱い |
| `channel` | 任意 | ルームエイリアス（`#name:server` 形式） |
| `room_id` | 任意 | ルーム ID（`!xxxx:server` 形式） |

⚠ **スキーマが `additionalProperties: false` なので、この 4 つ以外のキーは書けない。**`config/schema/source.yaml` の `hooks` を参照。

⚠ **`channel` / `room_id` は matrix-webhook 側の解釈**で、`WebhookShrieker` はペイロードに載せるだけ。Slack / Discord / モロヘイヤ宛に書いても無視される。

#### `type: tsunagal` — Tsunagal（matrix-webhook）宛 (#1493)

📌 **エントリのある投稿では `title` も送る**（`[prefix] 題`・4.22.0・#1825）。matrix-webhook はこれをスレッドの見出しにする（60 文字で切るのは matrix-webhook 側）。予定のソース（エントリが Hash）も同じ。エントリの無い投稿（固定の本文など）は送らない。

🔴 **matrix-webhook は `text` / `channel` / `room_id` / `format`（と上の `title`）しか見ない。**未知のフィールドは黙って無視されるので、`WebhookShrieker` が積む `spoiler_text` は**エラーにもならずに落ちていた**。同じソースをモロヘイヤと matrix-webhook の両方へ流すと、**Matrix 宛だけ CW の内容が消える。**

`type: tsunagal` を書くと `TsunagalWebhookShrieker` が選ばれ、**CW を本文の先頭へ畳んで送る**（`spoiler_text` ＋ 空行 ＋ 本文）。⚠ **Matrix に CW の標準は無い**ので、これは独自の見せ方。

⚠⚠ **`type` を書かないと従来どおり CW は落ちる。**`room_id` の有無のような暗黙判定は**しない** — `channel` は Slack でも意味を持つので判定に使えず、「Matrix 固有なのは `room_id` だけ」という前提に乗ると、**`channel` だけで書かれた宛先（本番の 3 ソースがこの形）を取りこぼす**。

⚠ **クラス名が `Matrix～` でないのは意図的。**喋る相手は Matrix の Client-Server API ではなく `tsunagal/matrix-webhook` という HTTP webhook なので、`MatrixShrieker` は将来 C-S API を実装するときのために空けてある。

## 第三者が書ける URL を取りにいく経路 (#1666)

フィードの書き手（第三者）が決める URL を、tomato 自身が GET する経路は 2 つある。どちらも**取りにいく先のホストを検証する**（`Ginseng::PublicHost.validator`。初段もリダイレクトの各ホップも）。

| 経路 | 何を取りにいくか | 効くソース |
| --- | --- | --- |
| 添付（`RemoteAttachment`） | フィードの enclosure（1 エントリ 1 本。複数あれば先頭）を取り、投稿先へ上げる | `/dest/mastodon` / `/dest/misskey` の**直接経路**だけ。⚠ Webhook は `image_url` を渡すだけで、取りにいくのはモロヘイヤ側 |
| リモートのタグ付け（`Entry#nokogiri`） | エントリの URL のページ（h1〜h3 / title / meta のテキスト） | `/dest/mulukhiya/tagging/enable: true` のソース |

落ちるのは、IP アドレスのリテラル・ドットを含まない名前（`localhost`）・内部や予約アドレスに解決される名前・解決できない名前・それらへのリダイレクト。要求は 1 本も出ない。⚠ **`/etc/hosts` は見ない**（DNS だけ）。⚠ **名前解決の一時的な失敗も同じ扱いで、再送しない。**🔴 **プロキシ環境（`http_proxy` / `https_proxy`）では添付が全部落ち、リモートのタグ付けもソースのタグだけになる**（どちらも、検証したアドレスへ接続を固定できないため）。⚠ **IP アドレスを直に書いた画像 URL（`http://203.0.113.1/a.png`）も落ちる**（公開のアドレスでも）。

- 📌 **添付になるのは RSS の `<enclosure>` と Atom の `<link rel="enclosure">` だけ（4.24.0・#1850）。**4.23.0 までは iTunes の RSS（`xmlns:itunes` のあるフィード）でしか動いていなかった。`media:thumbnail` / `media:content` は拾わない（GitHub の `releases.atom` では作者のアイコンが入る）。RSS の中の `<atom:link rel="enclosure">`（Mastodon 公式ブログ）も拾わない。⚠ Webhook 宛てにも `image_url` として渡る。⚠ **種類（`type`）は見ない**＝音声・動画・PDF も渡る（直接経路では 99 MiB まで取りにいき、投稿先が断れば `attachment dropped`）。http / https 以外の URL と相対 URL は落とす（`enclosure dropped`）
- 🔴 **取れなかった添付は落とし、本文は投稿する。**ログに warn `attachment dropped`（`source` / `shrieker` / `host` / `error`）が残る。⚠ 添付の失敗で投稿ごと落とすと、**enclosure に 1 本おかしな URL が混ざっただけでそのエントリが宛先に届かなくなる**（Entry は作成済みなので次の run でも拾われない）
- リモートのタグ付けが拒否されたら、ソースのタグだけで投稿する（ログに error）
- ⚠ **添付の検証は gem（ginseng-fediverse 6.0.0 以降）の既定。**tomato 側に自前の検証は置いていない＝版を戻すと守りも消える（`RemoteAttachmentTest` が赤くなる）

### フィードと iCalendar の取得（4.20.0・#1688）

フィード（FeedSource とその子）と iCalendar（IcalendarSource の URL）の取得は、**初段のホストを検証しない**。運用者が書いた URL なので信頼でき、LAN 内の取得元（google-news-rss-cleaner の `scylla.b-shock.local:3000` など）を含むため。

- 🔴 **別のホストへのリダイレクト先だけを `Ginseng::PublicHost` で検証する。**配信元が 3xx で内部ホストを指すと、そこへは GET しない（`Ginseng::GatewayError: Rejected host '…'`・run は error）。上の 2 経路と落ちる条件は同じ
- ⚠ **同じホストへのリダイレクト（http → https・パスの移動）は初段と同じ扱いで追う。**2026-11-07 の実測では、本番で初段が 3xx を返すのは 2 件で、どちらも同じホスト
- ⚠ **LAN 内の取得元が別の LAN 内ホストへリダイレクトすると落ちる。**取得先を最終の URL で書き直す
- ⚠ **転送先の名前解決の失敗・時間切れも `Rejected host` になり、やり直しも効かない**（メッセージに ` (unresolvable…)` が付く）。一時的な DNS の揺れなら次の定期実行で戻る
- 📌 Sentry では理由ごとに別のイシューになる（#1785・#1807）: 内部ホストなどを拒んだものは `reason: rejected_host`、名前が解決できなかったものは `reason: unresolvable_host`。どちらも YouTube の毎日の 404 などとは別。理由は ginseng-core 7.1.0 の `GatewayError#rejection` で見ている（`FeedSource` が包み直すときに持ち越す）
- ⚠ ginseng-core 7.1.0 から、拒否 1 件ごとに gem 自身も error 行（`gave_up: rejected_host` / `unresolvable_host`）を出す。run の error 行と合わせて 2 行になる
- ⚠ **別のポート・https → http へのリダイレクトは、別のホストと同じく `PublicHost` に掛かる**（4.22.0・#1800。4.21.0 までは validator がホスト名しか受けず「同じホスト」として通っていた）
- 📌 **本文の大きさに上限がある**（`/http/max_bytes`・既定 10 MiB・4.22.0・#1781）。超えたら読むのをやめて `Ginseng::TooLargeError`（run は取得段の error）。エントリのページ（リモートのタグ付け）も同じ上限。本番のフィードは大きいもので 200 KB 未満
- 実装は `TomatoShrieker::HTTP#get_configured`

## モロヘイヤ連携

- `/dest/mulukhiya/enable` — モロヘイヤ経由の投稿（**既定は false**。`true` と書いたときだけ有効。`/dest/mulukhiya` を書くなら `enable` は必須）
- `/dest/mulukhiya/url`, `/dest/mulukhiya/tagging/enable` — ハッシュタグ自動付与
  - 🔴 **タグ付けの問い合わせが失敗したら、ソースのタグ（`/dest/tags`）だけで投稿する**（ログに warn `remote tags dropped` と同じ文言の Sentry の warning・4.20.0・#1754）。⚠ 監視（healthz）は緑のまま。本文を持つソース（`common.erb`・PieFed）もエントリ（`Entry#tags`）も同じ（エントリの warn と Sentry は 4.21.0 から・#1785）。エントリのページを取れなかったときも同じ文言で、ソースのタグと `extra_tags` は残す（ログは `reason: entry page`・4.22.0・#1806）。⚠ ginseng-fediverse 7.0.0 から、モロヘイヤが 3xx を返すと失敗になる（追わない）。`/dest/mulukhiya/url` は最終の URL で書く
- Webhook digest・カスタムフィード連携の詳細: [mulukhiya-toot-proxy 連携ドキュメント](https://github.com/pooza/mulukhiya-toot-proxy/blob/develop/docs/tomato-shrieker-integration.md)

### タグ処理の責務分担

- tomato-shrieker は `dest.tags` / `extra_tags` / モロヘイヤ remote_tagging で集めたタグを**そのまま投稿に乗せる**（短いタグも含めて素通し）
- 短いタグや表示上ノイズになるタグの除外はモロヘイヤ側の責務。短タグフィルタは表示・配信品質ポリシーが集まるあちら側で実装する
- v4.1.2 以前は `Source#create_tags` / `Entry#tags` に 2 文字以下を落とす `select!` が入っていたが、Ruby 4.0 で `Ginseng::Fediverse::TagContainer#delete` が無限再帰するインシデント (#1447) を機に削除した

### Webhook digest の取り扱い (運用注意)

WebhookShrieker → モロヘイヤの URL は `POST /mulukhiya/webhook/{digest}` で、digest = `SHA256(SNS URI + OAuth トークン + 暗号化 salt)`。**3 要素のいずれかが変わると全 Webhook URL が無効になる** (モロヘイヤ #4106 / v5.2.1 で `/crypt/salt` 廃止試行 → 全投稿 404 のインシデント)。回帰テストはモロヘイヤ側の `test/unit/model/webhook_digest.rb`。

## CommandSource

- `/ruby/jit` — `true` なら CommandSource の子プロセスに `RUBY_YJIT_ENABLE=yes` を渡す。既定は `false`（本番は `local.yaml` で `yes`）
- ⚠ **v4.13.0 より前は既定値が無く、`local.yaml` に書いていない環境では CommandSource に触れた時点で `ConfigError` になっていた (#1614)**
- 🔴 **コマンドには締切がある (#1703)。**`/source/timeout`（IcalendarSource は `/source/ical/timeout`）に秒か Rufus の duration（`10m` など）で書く。未指定なら `/command/timeout/seconds`（既定 600 秒。本番の最長は約 100 秒・2026-10-25 実測）。`0` は締切なし
  - 締切が来たら子のプロセスグループへ TERM → 2 秒の猶予 → KILL（pooza/ginseng-core#684）。その run は `Timeout::Error` の取得段の失敗になる
  - ⚠ 4.17.x までは締切が無く、戻らないコマンドはそのソースの以後の実行を塞いでいた（`overlap: false` なので発火はスキップされ続け、IcalendarSource のリマインドもコマンドの直列化で待たされる）
  - ⚠ `sudo` で別のユーザーへ降りた子・`setsid` でグループを抜けた子孫は止められない。締切で戻りはするが、相手は動き続ける
- 🔴 **コマンドの出力には上限がある (#1829)。**`/command/max_bytes`（既定 1 MiB・stdout / stderr のそれぞれ・ソースごとには変えられない）。超えたら締切と同じく子のプロセスグループを止め、その run は `Ginseng::TooLargeError` の取得段の失敗になる（文言にコマンドも出力も載らない）

## 暗号化

- `/crypt/password` — アクセストークン等の暗号化用パスワード（PieFedShrieker で使用）
- `bin/crypt.rb` で暗号化、`bin/decrypt.rb` で復号

## スケジュール形式

3形式から選択。指定方法は [rufus-scheduler](https://github.com/jmettraux/rufus-scheduler) に準じる。

| 形式 | キー | 例 |
|------|------|-----|
| 定期実行 | `/schedule/every` | `5m`, `1h`, `1d` |
| cron | `/schedule/cron` | `'0 6 * * *'` |
| 指定時刻 | `/schedule/at` | `'2026/5/18 18:00'` |

### 失敗した run のやり直し（`/schedule/retry`・#1585）

**1 件も配信できずに error で終わった run を、あとでやり直す。**日付で中身が決まるソース（記念日・予定）向けの opt-in。取得先が数分おかしいだけで、その日ぶんを丸ごと失い、翌日の run では取り返せないため（#1578・dqdai-anniv の GAS の不調）。

```yaml
schedule:
  cron: '1 0 * * *'
  retry:
    times: 2        # やり直す回数の上限（既定 1・10 まで）
    interval: 15m   # 失敗からやり直すまでの間（秒か duration 形式・既定 15m）
```

- `retry: {}` と書けば既定のまま有効になる。書かなければやり直さない
- 🔴 **1 件でも配信していたらやり直さない。**届いた宛先へもう一度投稿することになる。やり直すのは「取得で落ちた」「宛先が全部落ちた」run だけ
- ⚠ **FeedSource 系（GoogleNews・YouTube・GitHub を含む）は「取得で落ちた」run だけ。**投稿の前にエントリを記録するので、宛先が全部落ちた run をやり直しても、記録済みとして飛ばして何も投稿しない（#1741 の Codex P2）。CommandSource・IcalendarSource は毎回出力し直すので、宛先が全部落ちた run もやり直す
- やり直しの run も `source_run_log` に 1 行ずつ残る。落ちた事実は消えず、成功すれば `error_streak` が切れる。⚠ やり直しを待つ間は、`error_streak_threshold` に達していれば healthz は 503
- ⚠ やり直しの行も `error_streak`・`error_rate_24h` に数える。1 日ぶんが丸ごと落ちると streak は 1 + `times` 進むので、しきい値を緩めたソース（YouTube の 28）に足すと効き方が変わる
- やり直しは一度きりのジョブ（同じ tag）。定義を変えた `source reload` や再起動で、本体のジョブと一緒に外れる（待っていたやり直しは走らない）
- ⚠ HTTP の再送（`/http/retry/limit`）を使い切った後の話。間隔は取得先が立ち直るのを待つ長さにする
- IcalendarSource のリマインド（`/schedule/remind`）はやり直さない

### 開始直前のリマインド（`/schedule/remind`・IcalendarSource）

**時刻のある予定を、始まる少し前にもう一度流す。**本体の事前告知（`/source/days` 日前から毎日）とは別のジョブで、`minutes` 分ごとに走り、その間に始まる予定を拾う。

```yaml
schedule:
  cron: '0 0 * * *'
  remind:
    enable: true   # true のときだけ立てる（既定は立てない）
    minutes: 5     # 何分ごとに見るか＝何分前までに始まる予定を流すか（既定 5・1 以上）
```

| キー | 意味 |
|------|------|
| `/schedule/remind/enable` | `true` でリマインドのジョブを立てる。IcalendarSource だけが使う（ほかのソースに書いても無視） |
| `/schedule/remind/minutes` | 間隔（分）。`0` や負の値は起動が倒れるので、スキーマと `source reload` の両方で弾く（#1570） |

- 終日の予定は流さない。テンプレートには `remind: true` が渡る（`views/calendar.erb` が見出しを変える）
- ⚠ コマンドのソースは、リマインドのたびにコマンドも走る（5 分なら 1 日 288 回・上の「コマンドの出力を iCalendar として読む」）
- ⚠ リマインドは run_log に書かない（本体の run の判定に混ぜない）。失敗はログの error と Sentry（`job: remind`・#1781）に出る。やり直し（`/schedule/retry`）もしない
