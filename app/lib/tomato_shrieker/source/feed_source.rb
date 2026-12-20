require 'feedjira'

# 🔴 **普通の RSS / Atom の enclosure を `enclosure_url` に読む (#1850)。**feedjira の既定で `enclosure_url` に
# 入るのは iTunes の RSS だけで、RSS は `image` に写し、Atom の `<link rel="enclosure">` は rel を捨てる。
# ⚠ **`image` を代わりに使わない。**`media:thumbnail` / `media:content` と同じ欄で、GitHub の `releases.atom` では
# 作者のアイコンが入る＝リリースの投稿のたびにアイコンが添付される（本番 4 本で実測）。
Feedjira::Feed.add_common_feed_entry_element(:enclosure, value: :url, as: :enclosure_url)
Feedjira::Feed.add_common_feed_entry_element(:link, value: :href, as: :enclosure_url,
  with: {rel: 'enclosure'})

module TomatoShrieker
  class FeedSource < Source
    include KeywordFilterable

    # 配信まで到達せずに落ちたエントリを `shrieker_errors` に積むときのキー (#1485)。
    #
    # ⚠⚠ **`self.class` を使わない。**以前は `"#{self.class}#fetch"` だったので
    # `TomatoShrieker::GoogleNewsSource#fetch` / `...YouTubeChannelSource#fetch` と
    # **サブクラスの数だけキーが増え**、宛先別の分布（`MastodonShrieker` 等）と
    # 同じ Hash に足し込まれて `/status.json` が読めなくなっていた。
    # ⚠ ソース ID は run_log の行が持っているので、クラス名は冗長。
    FETCH_FAILURE_KIND = 'source#fetch'.freeze
    # 🔴 **保存（`Entry.insert`）の後で落ちたエントリの種別 (#1574)。**⚠⚠ `source#fetch` と
    # 分ける: 保存の前（解析）で落ちたエントリは行が無いので**次の run で拾い直せる**が、
    # 保存の後で落ちたエントリは unique 制約で二度と取得されない＝**恒久的に失われる**。
    # `SourceRunLog#lost_entry_count` が数えるのはこちらだけ（#1685 の Codex P2）。
    ENTRY_FAILURE_KIND = 'source#entry'.freeze

    def initialize(params)
      super
      @http = HTTP.new
      @http.base_uri = uri
      # フィードの取得元は間欠的に 404 を返すことがある (#1500)。
      # 取得の GET だけに効かせる。宛先への POST は既定どおり再送しない。
      @http.retry_not_found = true
    end

    def exec
      if touched?
        fetch {|entry| entry.shriek(stats: @delivery_stats)}
      elsif entry = fetch.to_a.last
        entry.shriek(stats: @delivery_stats)
      end
    end

    # 投稿の前にエントリを記録するので、やり直しでは出し直せない（`Source#replays_entries?`）。
    def replays_entries?
      return false
    end

    def keep_years
      return self['/keep/years'] || 3
    end

    def clear
      dataset = Entry.dataset.where(feed: hash)
      dataset.destroy
    rescue => e
      logger.error(source: id, error: e)
    end

    def templates
      @templates ||= {
        default: Template.new(self['/dest/template'] || 'title'),
      }
      return @templates
    end

    def create_template(type = :default, status = nil)
      template = super
      template[:feed] = self
      return template
    end

    def time
      unless @time
        records = Entry.dataset
          .select(:published)
          .where(feed: hash)
          .order(Sequel.desc(:published))
          .limit(1)
        @time = records.first&.published
      end
      return @time
    end

    def touched?
      return time.present?
    end

    # entry テーブルは run_log の保持期間に縛られないので、
    # 「3 年半配信していない」ような長期の沈黙もここから拾える (#1470)。
    def last_delivered_at_fallback
      return time
    end

    def touch
      Entry.create(entries.max_by(&:published), self)
      logger.info(source: id, message: 'touch')
    end

    def entries(&block)
      return enum_for(__method__) unless block
      feed = feedjira
      @feed_title = feed.title
      feed.entries
        .sort_by {|entry| entry.published.to_f}
        .each {|entry| entry.title = fedi_sanitize(entry.title)}
        .each(&block)
    end

    def fetch
      return enum_for(__method__) unless block_given?
      in_threads = Parallel.processor_count * 2
      # 🔴 **`entries` を取り出してから段を立てる (#1586)。**⚠⚠ `entries` の評価自体が
      # 落ちる run（YouTube の 404 等）は**取得段**なので、ここへは到達しない
      # ＝ しきい値の緩和が効いてよい側。
      targets = target_entries
      # ⚠ `templates` のメモ（`||=`）はスレッドセーフでないので、`Parallel.each` の前に暖める
      # (#1489)。暖めないと初回だけスレッドの数だけ ERB をコンパイルしうる（結果は壊れない）。
      templates
      Parallel.each(targets, in_threads:) do |entry|
        # 🔴🔴 **段は `create_record` が配信対象の行を返してから立てる (#1622)。**
        #
        # ⚠⚠ `targets` は `ignore_entry?` で絞っただけの**生のフィード項目**で、
        # **まだ重複判定を通していない**。重複判定は `Entry.create` が
        # `Sequel::UniqueConstraintViolation` を掴んで nil を返すここで初めて起きる。
        # ループの外で立てると、**既知エントリしか無い run（＝平常時のほぼ全 run）でも
        # `entry_stage: true`** になり、`DeliveryStats#enter_entry_stage!` の
        # 「エントリが 0 件なら呼ばない。失うものが無い run で緩和を潰さない」という
        # 宣言と食い違う。⚠ **失うものが 1 件も無いのに `error_streak_threshold` が
        # 28 → 1 に潰れ、一過性の失敗 1 回で 503** になる。
        #
        # ⚠ `yield` の手前なので `create_template` / `enclosures` 由来の失敗 (#1473) は
        # これまでどおり段の中側。⚠ `@mutex` 保護済みなので `Parallel.each` の
        # スレッドから呼んで安全。
        inserted = false
        next unless record = create_record(entry)
        inserted = true
        @delivery_stats&.enter_entry_stage!
        yield record
      rescue => e
        record_entry_failure(e, inserted)
      end
    end

    # 配信の候補（`ignore_entry?` で落とした残り）。⚠ `ignore_entry?` は 1 件ずつの判定なので、
    # 同じ run の中の候補どうしを比べたいサブクラス（`GoogleNewsSource`・#1820）はここを上書きする。
    def target_entries
      return entries.reject {|v| ignore_entry?(v)}
    end

    def ignore_entry?(entry)
      return true if keyword && !hot_entry?(entry)
      return true if negative_keyword && negative_entry?(entry)
      return false
    end

    def create_record(entry)
      return Entry.create(entry, self)
    end

    def hot_entry?(entry)
      return entry.title&.match?(keyword) || entry.summary&.match?(keyword)
    end

    def negative_entry?(entry)
      return true if entry.title&.match?(negative_keyword)
      return true if entry.summary&.match?(negative_keyword)
      return true if entry.content&.match?(negative_keyword)
      return false
    end

    def uri
      uri = Ginseng::URI.parse(self['/source/feed'])
      uri ||= Ginseng::URI.parse(self['/source/url'])
      return uri.normalize if uri&.absolute?
    end

    # ⚠ 包み直すときは、拒否の理由（`GatewayError#rejection`・ginseng-core 7.1.0）を持ち越す。
    # 落とすと `Source#run_error_sentry_options` が拒否を見分けられない (#1807)。
    def feedjira
      return Feedjira.parse(@http.get_configured(uri).body)
    rescue => e
      error = Ginseng::GatewayError.new("Invalid feed #{id} (#{uri}) #{e.message}")
      error.rejection = e.rejection if e.respond_to?(:rejection)
      raise error
    end

    # ⚠ **`/dest/prefix` が無ければフィードの題を使う。run の中では取得し直さない（#1832）。**
    # テンプレート（`summary_with_title` など）と Tsunagal のスレッドのタイトルがエントリごとに
    # 呼ぶので、以前は投稿 1 件ごとにフィードの GET が 1 回増えていた。⚠ 題は `entries` が読んだ
    # ときに覚える＝run ごとに新しくなる（題の無いフィードは nil のまま・#1849）。run の外（CLI の `summary` など）では取りにいく。
    def prefix
      return super || @feed_title if defined?(@feed_title)
      return super || feedjira.title
    end

    def create_uri(href)
      uri = @http.create_uri(href)
      uri.fragment ||= self.uri.fragment
      return uri.normalize if uri&.absolute?
    end

    def summary
      values = {id:}
      values[:entries] = target_entries.map do |entry|
        {
          date: entry.published.strftime('%Y/%m/%d %R'),
          title: entry.title,
          link: entry.url,
          ignore: ignore_entry?(entry),
        }
      end
      return values
    end

    def self.all(&block)
      return enum_for(__method__) unless block
      Source.all.grep(self).each(&block)
    end

    private

    # エントリ 1 件ぶんの失敗を計上して報告する。⚠ ループは続ける（1 件の失敗でフィードを止めない）。
    def record_entry_failure(error, inserted)
      # create_record / create_template / enclosures 由来の失敗は Entry#shriek に
      # 到達しないので、ここで計上しないと run が no-op success になる (#1473)。
      #
      # ⚠⚠ **計上を先に打つ (#1485)。**この rescue で `/healthz` を赤にできるのは
      # run_log への計上だけで、Sentry と logger は報告でしかない。報告を先に打つと、
      # 壊れた例外メッセージ（#1469 の族）でそこが落ちたときに **失敗がまったく
      # 計上されず run が no-op success に戻る**＝ #1473 が塞いだ穴が開き直す。
      # ⚠ 保存の後か前かで種別を分ける (#1574)。`Entry.create` の中で保存の後に落ちた
      # ぶんは、例外に `Entry::Inserted` の印が付いて上がってくる。
      lost = inserted || error.is_a?(Entry::Inserted)
      @delivery_stats&.record_failure(lost ? ENTRY_FAILURE_KIND : FETCH_FAILURE_KIND, error)
      # 🔴 **`/healthz` を 503 にするのに Sentry へ出ないエラーを作らない (#1485)。**
      # 既存の失敗チャンネル（`Source#shriek` の shrieker 失敗、run 全体の例外）は
      # 送っているのに、4.5.0 で新設したこの経路だけ送っていなかった。
      # ⚠ シークレットは `SentryScrubber` が落とす (#1467)。
      # ⚠ タグも保存の前後で分ける。`fetch` は拾い直せる失敗、`entry` は恒久的な取りこぼし。
      if Sentry.initialized?
        Sentry.capture_exception(error,
          tags: {source: id, stage: lost ? 'entry' : 'fetch'})
      end
      logger.error(source: id, error:)
    end
  end
end
