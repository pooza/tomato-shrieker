module TomatoShrieker
  class EntryTest < TestCase
    # 🔴 **エントリはフィクスチャで作る。`disable?` は持たない (#1597)。**
    #
    # ⚠⚠ 以前は `return true if Entry.dataset.empty?` で `disable?` していたので、
    # **まっさらな DB では 7 件が丸ごと omission** だった。CI は毎回まっさらなので
    # **この 7 件は CI で一度も走っていない**。手元では前の run が残したエントリの
    # 有無で結果が変わり、同じコミットで omission 数が振れた
    # ＝ **失敗しないのではなく、実行されていない**（しかも実行されないこと自体が
    # run ごとに変わるので、omission 数を目印にもできない）。
    #
    # ⚠ **開発機の実エントリを見に行かない。**`Entry.dataset.all` から条件に合う
    # エントリを `find` する作りだと、当たるかどうかが開発機ごとに変わり、
    # **assertion が 1 つも走らないまま緑になる**ケースが残る。
    # ⚠⚠ **衝突しにくい ID にする（#1612 の Codex P2）。**`clear_fixtures` は
    # この ID の行を無条件に消すので、**開発機に同名の実ソースがあると実データを
    # 消してしまう**（`bin/test.rb` は運用と同じ永続 DB を使う）。
    # ⚠ `__test_feed_source__` / `__test_source_run_log__` と同じ命名に揃える。
    FEED_ID = '__test_entry_fixture__'.freeze

    # ⚠ **1 件目はエンクロージャあり、2 件目は無し。**どちらの経路も必ず通す。
    # ⚠ `entry` テーブルの unique index は (feed, title, url) なので両方ずらす。
    FIXTURES = [
      {
        title: 'フィクスチャ 1（エンクロージャあり）',
        summary: 'エンクロージャを 2 件持つエントリ',
        url: 'https://feed.example.test/entries/1',
        enclosure_url: [
          'https://feed.example.test/pic/1.png',
          'https://feed.example.test/pic/2.png',
        ].to_json,
        extra_tags: ['fixture'].to_json,
      },
      {
        title: 'フィクスチャ 2（エンクロージャなし）',
        summary: 'エンクロージャを持たないエントリ',
        url: 'https://feed.example.test/entries/2',
        enclosure_url: [].to_json,
        extra_tags: [].to_json,
      },
    ].freeze

    def setup
      clear_fixtures
      @entries = FIXTURES.map do |values|
        Entry[Entry.insert(values.merge(feed: FEED_ID, published: Time.now))]
      end
    end

    # ⚠ **`super` を呼ぶ。**`TestCase#teardown` が `config.reload` と
    # `WebMock.reset!` を持っている。
    def teardown
      clear_fixtures
      super
    end

    # 🔴 **落ちた run の残骸も消す。**`setup` の手前でも消しておかないと、
    # teardown まで到達しなかった run の行が unique 制約に当たって
    # **次の run が丸ごと error になる**。
    def clear_fixtures
      Entry.where(feed: FEED_ID).delete
    end

    test 'フィクスチャのエントリが作られているか' do
      assert_equal(FIXTURES.size, @entries.size)
      assert_equal(FIXTURES.size, Entry.where(feed: FEED_ID).count)
    end

    def test_feed
      @entries.each do |entry|
        assert_kind_of(FeedSource, entry.feed)
        assert_equal(FEED_ID, entry.feed.id)
      end
    end

    # #1666: エントリの URL は第三者が決める。内部ホストへは要求を出さない。
    def test_nokogiri_rejects_internal_host
      entry = Entry[Entry.insert(
        feed: FEED_ID,
        title: 'フィクスチャ（内部ホスト）',
        url: 'http://127.0.0.1/secret',
        enclosure_url: [].to_json,
        extra_tags: [].to_json,
        published: Time.now,
      )]

      error = assert_raise(Ginseng::GatewayError) {entry.nokogiri}
      assert_match(/Rejected host/, error.message)
      assert_not_requested(:any, /127\.0\.0\.1/)
    end

    def test_create_template
      @entries.each do |entry|
        assert_kind_of(Template, entry.create_template)
        assert_kind_of(Template, entry.create_template(:default))
      end
    end

    # #1473: 握り潰して nil を返すと FeedSource#fetch が `next` で読み飛ばし、
    # record_failure に到達せず run が no-op success になる
    def test_create_reraises_unexpected_error
      assert_raise(NoMethodError) do
        Entry.create(Object.new, FeedSource.all.first)
      end
    end

    # 🔴🔴 **#1622 の Codex P2: insert が通った後に落ちたら段を立てる。**
    #
    # ⚠⚠ ここまで来ると**行は残る**ので、そのエントリは次の run で
    # `Sequel::UniqueConstraintViolation` に化けて**二度と配信されない**。
    # `FeedSource#fetch` の rescue は `enter_entry_stage!` の手前なので、ここで
    # 立てないと**恒久的な取りこぼしが「取得段の失敗」＝緩和が効く側**に分類され、
    # `error_streak_threshold` を緩めているソースでは 503 が立たない。
    def test_create_marks_entry_stage_when_it_fails_after_insert
      stats = DeliveryStats.new
      source = stage_source(stats)

      error = nil

      with_deliverable_stub(-> {raise 'boom after insert'}) do
        error = assert_raise(RuntimeError) {Entry.create(stage_values, source)}
      end

      assert_kind_of(Entry::Inserted, error, '保存の後に落ちた印が無い (#1574)')

      assert_true(stats.entry_stage?, '行は残るのに緩和が効く側に落ちている')
      assert_equal(FIXTURES.size + 1, Entry.where(feed: FEED_ID).count, '行が残っていない')
    end

    # 🔴 **#1630: insert の後で DB が混んでも、再試行しない（失敗として上げる）。**
    #
    # ⚠⚠ `begin` の先頭へ戻る再試行は insert をもう一度打つので、**自分が入れた行に
    # 当たって `UniqueConstraintViolation` → `nil`**＝行は残るのに失敗がどこにも残らない。
    # ⚠ 素の `SQLite3::BusyException` と、Sequel が包み直した形の両方で見る。
    def test_create_does_not_retry_when_busy_after_insert
      wrapped = Sequel::DatabaseError.new('SQLite3::BusyException: database is locked')
      [SQLite3::BusyException.new('database is locked'), wrapped].each do |error|
        Entry.where(feed: FEED_ID, url: stage_values[:url]).delete
        stats = DeliveryStats.new
        calls = 0
        busy = lambda do
          calls += 1
          raise error
        end

        with_deliverable_stub(busy) do
          assert_raise(error.class) {Entry.create(stage_values, stage_source(stats))}
        end

        assert_equal(1, calls, "#{error.class}: 再試行している")
        assert_true(stats.entry_stage?, "#{error.class}: 行は残るのに段が立っていない")
      end
    end

    # ⚠ insert より手前（パース失敗）で落ちたら立てない。**失うものが無い。**
    def test_create_does_not_mark_entry_stage_when_it_fails_before_insert
      stats = DeliveryStats.new
      source = stage_source(stats)

      error = assert_raise(NoMethodError) {Entry.create(Object.new, source)}

      assert_false(stats.entry_stage?, 'insert していない run で緩和を潰している')
      assert_not_kind_of(Entry::Inserted, error, '保存していないのに印が付いている (#1574)')
    end

    # ⚠ 既知のエントリ（unique 制約）は insert が通っていないので立てない。
    def test_create_does_not_mark_entry_stage_for_duplicates
      stats = DeliveryStats.new
      source = stage_source(stats)
      values = stage_values

      Entry.create(values, source)
      stats2 = DeliveryStats.new
      Entry.create(values, stage_source(stats2))

      assert_false(stats2.entry_stage?, '重複で緩和を潰している')
    end

    # 🔴 **#1489: 作ったエントリは、渡したソースそのものを持つ。**以前は配信のたびに
    # `FeedSource.all` で全ソースを作り直していた（テンプレートの ERB もエントリごとに再コンパイル）。
    def test_create_keeps_given_source
      Entry.where(feed: FEED_ID, url: stage_values[:url]).delete
      source = stage_source(DeliveryStats.new)
      created = nil
      original = Entry.method(:deliverable)
      Entry.define_singleton_method(:deliverable) {|entry, _feed| created = entry}
      Entry.create(stage_values, source)

      assert_same(source, created.feed)
    ensure
      Entry.define_singleton_method(:deliverable, original) if original
    end

    def stage_source(stats)
      source = FeedSource.new(
        'id' => FEED_ID,
        'source' => {'feed' => 'https://feed.example.test/f.rss'},
      )
      source.instance_variable_set(:@delivery_stats, stats)
      return source
    end

    def stage_values
      return {
        title: '#1622 の段のテスト',
        summary: 'insert は通るが直後に落ちる',
        url: 'https://feed.example.test/entries/entry-stage',
        published: Time.now,
      }
    end

    # ⚠⚠ **`remove_method` で戻さない。**元の Method を保存して差し戻す
    # （test/feed_source.rb の `with_sentry_stub` と同じ理由）。
    def with_deliverable_stub(body)
      original = Entry.method(:deliverable)
      Entry.define_singleton_method(:deliverable) {|*| body.call}
      yield
    ensure
      Entry.define_singleton_method(:deliverable, original) if original
    end

    def test_uri
      @entries.each do |entry|
        assert_kind_of(Ginseng::URI, entry.uri)
        assert_predicate(entry.uri, :absolute?)
      end
    end

    def test_enclosures
      with_enclosures, without_enclosures = @entries

      assert_equal(2, with_enclosures.enclosures.size)
      with_enclosures.enclosures.each do |uri|
        assert_kind_of(Ginseng::URI, uri)
        assert_predicate(uri, :absolute?)
      end
      assert_empty(without_enclosures.enclosures)
    end

    # 🔴 **#1839: 読めない URL は 1 本ずつ落とし、残りは使う。**以前は 1 本でも読めないと全部落ちた。
    def test_enclosures_skip_unreadable_uri
      entry = Entry.new
      entry.values[:enclosure_url] = [
        'https://feed.example.test/pic/1.png',
        'https://feed.example.test:99999/pic/2.png',
        'https://[feed.example.test]/pic/3.png',
        'https://feed.example.test/pic/4.png',
      ].to_json

      assert_equal(
        ['https://feed.example.test/pic/1.png', 'https://feed.example.test/pic/4.png'],
        entry.enclosures.map(&:to_s),
      )
    end

    def test_enclosures_broken_json
      entry = Entry.new
      entry.values[:enclosure_url] = '[broken'
      logged = capture_warns(entry)

      assert_empty(entry.enclosures)

      assert_equal(['enclosure dropped'], logged.map {|v| v[:message]})
    end

    # #1849: 落とした行から、どのエントリかを引ける。URL は出さない。
    def test_enclosure_dropped_carries_entry_id
      entry = @entries.first
      entry.values[:enclosure_url] = ['https://feed.example.test:99999/pic.png?sig=SECRET'].to_json
      logged = capture_warns(entry)

      assert_empty(entry.enclosures)
      assert_equal([entry.id], logged.map {|v| v[:entry]})
      assert_not_include(logged.to_s, 'SECRET')
    end

    # 4.24.0 リリース前レビュー: http / https 以外と相対 URL は渡さない。
    def test_enclosures_accept_only_http
      entry = Entry.new
      entry.values[:enclosure_url] = [
        'javascript:alert(1)', 'data:image/png;base64,AA', 'file:///etc/passwd', '/a.png', '//cdn.example.com/a.png',
        'HTTPS://feed.example.test/pic/1.png'
      ].to_json
      logged = capture_warns(entry)

      assert_equal(1, entry.enclosures.size)
      assert_equal(5, logged.size)
      assert_equal(['enclosure dropped'], logged.map {|v| v[:message]}.uniq)
    end

    # 🔴 4.24.0 リリース前レビュー: 読めない URL はログのマスクを素通りするので、投稿の行に添付の URL を出さない。
    def test_post_log_does_not_leak_enclosure_url
      entry = @entries.first
      entry.values[:enclosure_url] = ['http://exa mple/?sig=SECRET'].to_json
      logged = []
      fake = Object.new
      [:info, :warn].each {|level| fake.define_singleton_method(level) {|values| logged.push(values)}}
      entry.define_singleton_method(:logger) {fake}
      entry.feed.define_singleton_method(:shriek) {|**| 1}
      entry.shriek

      assert_include(logged.map {|v| v[:message]}, 'post')
      assert_not_include(logged.to_s, 'SECRET')
    end

    # 🔴 4.23.0 リリース前レビュー: iTunes の RSS は enclosure を JSON でない素の URL で保存する。
    # 1 本の URL として使い、warn は出さない（配信のたびに鳴っていた）。
    def test_enclosures_plain_url
      entry = Entry.new
      entry.values[:enclosure_url] = 'https://feed.example.test/pic/1.jpg'
      logged = capture_warns(entry)

      assert_equal(['https://feed.example.test/pic/1.jpg'], entry.enclosures.map(&:to_s))

      assert_empty(logged)
      entry = Entry.new
      entry.values[:enclosure_url] = nil

      assert_empty(entry.enclosures)
    end

    def capture_warns(entry)
      logged = []
      fake = Object.new
      fake.define_singleton_method(:warn) {|values| logged.push(values)}
      entry.define_singleton_method(:logger) {fake}
      return logged
    end

    def test_tags
      # ⚠ ソース側の `dest/tags` と `extra_tags` が合流する。どちらも落とさない。
      # ⚠⚠ `TagContainer#create_tags` が返すのは **`#` 付きの表記**。素の 'test' で
      # 照合すると通らない（`disable?` を外して初めて分かった）。
      tags = @entries.first.tags

      assert_predicate(tags, :present?)
      tags.each {|tag| assert_kind_of(String, tag)}
      assert_include(tags, '#test')
      assert_include(tags, '#fixture')
    end

    # 🔴 #1785: モロヘイヤのタグ付けが落ちても、ソースのタグと `extra_tags` は残す。
    # ⚠ `remote_tags` を丸ごとスタブすると `Source#remote_tags` の rescue を通らない（#1806）。
    #   モロヘイヤの呼び出しのほうを落とす。
    def test_tags_survive_remote_tagging_failure
      entry = @entries.first
      feed = entry.feed
      broken = Object.new
      broken.define_singleton_method(:search_hashtags) {|_status| raise Ginseng::GatewayError, 'Bad response 502'}
      feed.define_singleton_method(:remote_tagging?) {true}
      feed.define_singleton_method(:mulukhiya) {broken}
      entry.define_singleton_method(:nokogiri) {Nokogiri::HTML('<h1>x</h1>')}
      entry.instance_variable_set(:@tags, nil)
      tags = entry.tags

      assert_include(tags, '#test')
      assert_include(tags, '#fixture')
    end

    # 🔴 #1806: エントリのページを取れなくても、ソースのタグと `extra_tags` は残し、Sentry の warning に残す。
    def test_tags_survive_entry_page_failure
      entry = @entries.first
      feed = entry.feed
      feed.define_singleton_method(:remote_tagging?) {true}
      entry.define_singleton_method(:nokogiri) {raise Ginseng::GatewayError, 'Bad response 404'}
      entry.instance_variable_set(:@tags, nil)
      captured = []
      tags = with_sentry_stub(captured) {entry.tags}

      assert_include(tags, '#test')
      assert_include(tags, '#fixture')
      assert_equal('remote tags dropped', captured.first[:message])
      assert_equal(feed.id, captured.first[:tags][:source])
      assert_equal('entry_page', captured.first[:tags][:reason])
      # #1849: 宛先の失敗ではないので、`shrieker` のタグは付けない（`Entry` が入っていた）。
      assert_false(captured.first[:tags].key?(:shrieker))
      assert_equal(['{{ default }}', 'entry-page'], captured.first[:fingerprint])
    end

    # 4.22.0 リリース前レビュー: URL として読めないエントリでも、既定のタグと `extra_tags` は残す。
    def test_tags_survive_unparsable_entry_url
      entry = @entries.first
      entry.feed.define_singleton_method(:remote_tagging?) {true}
      entry.define_singleton_method(:url) {'http://exa mple.com/a b'}
      entry.instance_variable_set(:@uri, nil)
      entry.instance_variable_set(:@tags, nil)
      tags = with_sentry_stub([]) {entry.tags}

      assert_include(tags, '#test')
      assert_include(tags, '#fixture')
    end
  end
end
