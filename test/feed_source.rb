module TomatoShrieker
  class FeedSourceTest < TestCase
    FIXTURE_ID = '__test_feed_source__'.freeze

    def test_all
      assert_kind_of(Enumerator, FeedSource.all)
    end

    def test_feedjira
      FeedSource.all do |source|
        classes = [
          Feedjira::Parser::Atom,
          Feedjira::Parser::RSS,
          Feedjira::Parser::AtomYoutube,
          Feedjira::Parser::ITunesRSS,
        ]

        assert_kind_of(classes, source.feedjira)
      end
    end

    def test_keyword
      FeedSource.all.select(&:keyword).each do |source|
        assert_kind_of(Regexp, source.keyword)
      end
    end

    def test_negative_keyword
      FeedSource.all.select(&:negative_keyword).each do |source|
        assert_kind_of(Regexp, source.negative_keyword)
      end
    end

    def test_time
      FeedSource.all.select(&:touched?).each do |source|
        assert_kind_of(Time, source.time)
      end
    end

    def test_touched?
      FeedSource.all do |source|
        assert_boolean(source.touched?)
      end
    end

    def test_entries
      FeedSource.all do |source|
        assert_kind_of(Enumerator, source.entries)
        assert_predicate(source.entries.count, :positive?)
        source.entries.first(5).each do |entry|
          classes = [
            Feedjira::Parser::AtomEntry,
            Feedjira::Parser::RSSEntry,
            Feedjira::Parser::AtomYoutubeEntry,
            Feedjira::Parser::ITunesRSSItem,
          ]

          assert_kind_of(classes, entry)
        end
      end
    end

    # 🔴 **#1616: `present?` で取得しに行かないこと。**
    #
    # ⚠ 以前は `entries.present?` を上書きしていたが、`entries` は Enumerator なので
    # **中身を見ずに常に true** で、呼び出し元も無かった。直すと `source.present?` という
    # ありふれた書き方がネットワーク取得になるので、上書きごと消した（Object#present? に戻る）。
    def test_present_does_not_fetch
      source = FeedSource.new(fixture_params)
      source.define_singleton_method(:entries) {raise 'present? がフィードを取りに行った'}

      assert_predicate(source, :present?)
    end

    def test_uri
      FeedSource.all do |source|
        assert_kind_of(Ginseng::URI, source.uri)
      end
    end

    def test_prefix
      FeedSource.all do |source|
        assert_kind_of(String, source.prefix)
      end
    end

    # #1832: `/dest/prefix` の無いソースの prefix は、run の中ではフィードを取り直さない。
    def test_prefix_does_not_refetch_feed
      url = 'https://feed.example.test/prefix.rss'
      rss = <<~RSS
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>フィードの題</title><link>https://feed.example.test/</link>
        <item><title>a</title><link>https://feed.example.test/a</link><pubDate>Mon, 01 Jan 2024 00:00:00 +0000</pubDate></item>
        </channel></rss>
      RSS
      stub_request(:get, url).to_return(status: 200, body: rss)
      source = FeedSource.new('id' => FIXTURE_ID, 'source' => {'feed' => url})

      assert_equal(1, source.entries.to_a.size)
      3.times {assert_equal('フィードの題', source.prefix)}
      assert_requested(:get, url, times: 1)
    end

    # #1849: 題の無いフィードでも、エントリごとに取り直さない。
    def test_prefix_does_not_refetch_untitled_feed
      url = 'https://feed.example.test/untitled.rss'
      stub_request(:get, url).to_return(body: rss_item(''))
      source = FeedSource.new('id' => FIXTURE_ID, 'source' => {'feed' => url})
      source.entries.to_a

      3.times {assert_nil(source.prefix)}

      assert_requested(:get, url, times: 1)
    end

    # 🔴 #1850: 普通の RSS / Atom の enclosure を添付として読む。iTunes も同じ形（JSON の配列）で保存する。
    # ⚠ `media:thumbnail` / `media:content`（GitHub の `releases.atom` では作者のアイコン）は拾わない。
    def test_enclosures_are_read_from_feed
      enclosure = '<enclosure url="https://feed.example.test/a.png" type="image/png" length="1"/>'
      thumbnail = '<media:thumbnail url="https://feed.example.test/icon.png"/>'
      media = 'xmlns:media="http://search.yahoo.com/mrss/"'
      itunes = 'xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"'

      assert_equal(['https://feed.example.test/a.png'], parsed_enclosures(rss_item(enclosure)))
      assert_equal(['https://feed.example.test/a.png'], parsed_enclosures(rss_item(enclosure + thumbnail, media)))
      assert_equal(['https://feed.example.test/a.png'], parsed_enclosures(rss_item(enclosure, itunes)))
      assert_empty(parsed_enclosures(rss_item(thumbnail, media)))
      assert_empty(parsed_enclosures(rss_item('')))
      assert_equal(['https://feed.example.test/b.png'], parsed_enclosures(<<~XML))
        <?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>t</title><id>x</id><entry>
        <title>a</title><id>i</id><link rel="alternate" type="text/html" href="https://feed.example.test/1"/>
        <link rel="enclosure" type="image/png" href="https://feed.example.test/b.png"/>
        <updated>2026-12-20T00:00:00Z</updated></entry></feed>
      XML
    end

    # #1687: 保存の後で落ちたエントリは、Sentry のタグでも拾い直せる失敗と分ける。
    def test_lost_entry_is_tagged_as_entry_stage
      captured = []
      source = stub_entries(FeedSource.new('id' => FIXTURE_ID, 'source' => {'feed' => 'https://example.com/feed.rss'}), DeliveryStats.new)
      source.define_singleton_method(:create_record) {|_entry| :record}
      with_sentry_stub(captured) {source.fetch {|_record| raise 'boom'}}

      assert_equal('entry', captured.first[:tags][:stage])
    end

    # 🔴 **`shrieker_errors` のキーをクラス名に依存させない (#1485)。**
    # 以前は `"#{self.class}#fetch"` だったのでサブクラスごとにキーが増え、宛先別の
    # 分布（`MastodonShrieker` 等）と同じ Hash に足し込まれて `/status.json` が
    # 読めなくなっていた。
    def test_fetch_failure_kind_is_not_class_dependent
      stats = DeliveryStats.new
      [FeedSource, Class.new(FeedSource)].each {|klass| run_failing_fetch(klass, stats)}

      assert_equal({'source#fetch' => 2}, stats.shrieker_errors,
        'サブクラスごとにキーが増えている')
    end

    # 🔴 **`/healthz` を 503 にするのに Sentry へ出ないエラーを作らない (#1485)。**
    # 既存の失敗チャンネル（`Source#shriek` の shrieker 失敗、run 全体の例外）は
    # 送っているのに、4.5.0 で新設したこの経路だけ送っていなかった。
    def test_fetch_failure_is_captured_by_sentry
      captured = []
      with_sentry_stub(captured) {run_failing_fetch(FeedSource, DeliveryStats.new)}

      assert_equal(1, captured.size, '503 になるのに Sentry へ出ていない')
      assert_equal('fetch', captured.first[:tags][:stage])
      assert_equal(FIXTURE_ID, captured.first[:tags][:source])
    end

    # ⚠⚠ **報告より先に計上する (#1485)。**この rescue で `/healthz` を赤にできるのは
    # run_log への計上だけ。報告（logger）を先に打つと、壊れた例外メッセージ
    # （#1469 の族）でそこが落ちたときに **run が no-op success に戻る**
    # ＝ #1473 が塞いだ穴が開き直す。
    def test_fetch_failure_is_recorded_before_reporting
      stats = DeliveryStats.new
      source = stub_failing(FeedSource.new(fixture_params), stats)
      source.define_singleton_method(:logger) {raise 'logger boom'}
      begin
        source.fetch {|_record| nil}
      rescue StandardError
        nil
      end

      assert_equal({'source#fetch' => 1}, stats.shrieker_errors,
        '報告が落ちると計上まで落ちている')
    end

    # 🔴 **#1574 / #1685 の Codex P2: 保存の前に落ちたエントリと、後に落ちたエントリを分ける。**
    #
    # ⚠ 前（解析）は行が無いので次の run が拾い直す＝ `source#fetch`（取りこぼしに数えない）。
    # ⚠⚠ 後は unique 制約で二度と取得されない＝ `source#entry`（取りこぼし）。
    def test_fetch_failure_kind_tells_lost_from_retryable
      {
        '保存の前（印なし）' => [proc {|_entry| raise 'parse error'}, 'source#fetch'],
        '保存の後（Entry.create の中）' => [
          proc {|_entry| raise RuntimeError.new('after insert').extend(Entry::Inserted)}, 'source#entry'
        ],
      }.each do |label, (create_record, kind)|
        stats = DeliveryStats.new
        source = stub_entries(FeedSource.new(fixture_params), stats)
        source.define_singleton_method(:create_record, &create_record)
        source.fetch {|_record| nil}

        assert_equal({kind => 1}, stats.shrieker_errors, label)
      end
    end

    # ⚠ 保存は通り、その後（テンプレート・添付・配信の手前）で落ちた形も取りこぼし。
    def test_fetch_failure_after_create_record_is_lost
      stats = DeliveryStats.new
      source = stub_entries(FeedSource.new(fixture_params), stats)
      source.define_singleton_method(:create_record) {|_entry| :record}
      source.fetch {|_record| raise 'template broken'}

      assert_equal({'source#entry' => 1}, stats.shrieker_errors)
      assert_true(stats.entry_stage?)
    end

    # 🔴🔴 **#1622: 重複だけの run で段を立てない。**
    #
    # ⚠⚠ `targets` は `ignore_entry?` で絞っただけの**生のフィード項目**で、まだ重複判定を
    # 通していない。重複判定は `Entry.create` が `Sequel::UniqueConstraintViolation` を
    # 掴んで nil を返すところで初めて起きる。ループの外で段を立てると、**既知エントリ
    # しか無い run（＝平常時のほぼ全 run）でも `entry_stage: true`** になり、
    # **失うものが 1 件も無いのに `error_streak_threshold` が 28 → 1 に潰れて
    # 一過性の失敗 1 回で 503** になる。
    def test_entry_stage_not_marked_when_all_entries_are_known
      stats = DeliveryStats.new
      source = stub_entries(FeedSource.new(fixture_params), stats)
      # `Entry.create` が既知エントリで nil を返すのと同じ形
      source.define_singleton_method(:create_record) {|_entry| nil}
      source.fetch {|_record| nil}

      assert_false(stats.entry_stage?, '重複だけの run で緩和を潰している')
    end

    # ⚠ 新しいエントリが 1 件でも作られたら段は立つ（insert 済み＝取り返せない）。
    def test_entry_stage_marked_when_record_created
      stats = DeliveryStats.new
      source = stub_entries(FeedSource.new(fixture_params), stats)
      source.define_singleton_method(:create_record) {|_entry| :record}
      source.fetch {|_record| nil}

      assert_true(stats.entry_stage?)
    end

    # ⚠ `yield` の手前で立てるので、配信段の失敗 (#1473) はこれまでどおり段の中側。
    def test_entry_stage_marked_when_delivery_fails
      stats = DeliveryStats.new
      source = stub_entries(FeedSource.new(fixture_params), stats)
      source.define_singleton_method(:create_record) {|_entry| :record}
      source.fetch {|_record| raise 'template broken'}

      assert_true(stats.entry_stage?)
    end

    # 🔴 **#1805: 区切った後で実体参照をもう一段戻さない。**以前は `entries` で区切った後に
    # `EntryParser#parse` がもう一度 `.sanitize` を掛け、二重にエンコードした `&amp;amp;#64;` が
    # 区切りの後で `@` に戻っていた＝配信元がボットに任意のメンション・タグを付けさせられた。
    # ⚠ `fedi` / `mastodon` のどちらの口でも、保存するタイトルにメンションとタグの形が残らないこと。
    DOUBLE_ENCODED_RSS = <<~RSS.freeze
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel><title>t</title><link>https://example.com/</link><description>d</description>
      <item><title>&amp;amp;#64;alice@mastodon.example 見て</title><link>https://example.com/1</link><pubDate>Fri, 20 Nov 2026 00:00:00 +0000</pubDate></item>
      <item><title><![CDATA[&amp;#64;bob@mastodon.example と &amp;#35;spamtag]]></title><link>https://example.com/2</link><pubDate>Fri, 20 Nov 2026 00:01:00 +0000</pubDate></item>
      </channel></rss>
    RSS

    def test_stored_title_does_not_revive_sigils
      ['fedi', 'mastodon'].each do |mode|
        source = FeedSource.new(fixture_params.merge('dest' => {'sanitize' => mode}))
        source.define_singleton_method(:feedjira) {Feedjira.parse(DOUBLE_ENCODED_RSS)}
        titles = source.entries.map do |entry|
          parser = EntryParser.new(entry)
          parser.feed = source
          parser.parse[:title]
        end

        assert_equal(2, titles.size, mode)
        titles.each do |title|
          assert_no_match(/@alice@|@bob@|#spamtag/, title, "#{mode}: #{title}")
        end
      end
    end

    private

    def rss_item(body, namespace = '')
      return <<~XML
        <?xml version="1.0"?><rss version="2.0" #{namespace}><channel><item><title>a</title>
        <link>https://feed.example.test/1</link><pubDate>Sun, 20 Dec 2026 00:00:00 +0900</pubDate>#{body}
        </item></channel></rss>
      XML
    end

    # 保存する値（`EntryParser`）を、配信で読む側（`Entry#enclosures`）まで通す。
    def parsed_enclosures(xml)
      source = FeedSource.new(fixture_params)
      source.define_singleton_method(:feedjira) {Feedjira.parse(xml)}
      parser = EntryParser.new(source.entries.first)
      parser.feed = source
      entry = Entry.new
      entry.values.merge!(parser.parse)

      assert_kind_of(Array, JSON.parse(entry.enclosure_url))
      return entry.enclosures.map(&:to_s)
    end

    def fixture_params
      return {'id' => FIXTURE_ID, 'source' => {'feed' => 'https://example.com/f.rss'}}
    end

    def run_failing_fetch(klass, stats)
      stub_failing(klass.new(fixture_params), stats).fetch {|_record| nil}
    end

    # ⚠ ネットワークへ出ない。`entries` だけ差し替えて `fetch` のループを通す。
    # `create_record` は呼び出し側が用途ごとに差し替える。
    def stub_entries(source, stats)
      source.define_singleton_method(:entries) {|&block| block ? [:entry].each(&block) : [:entry].each}
      source.define_singleton_method(:ignore_entry?) {|_entry| false}
      source.instance_variable_set(:@delivery_stats, stats)
      return source
    end

    # ⚠ 「配信手前でエントリが落ちる」経路だけを通す。
    def stub_failing(source, stats)
      stub_entries(source, stats)
      source.define_singleton_method(:create_record) {|_entry| raise 'boom'}
      return source
    end
  end
end
