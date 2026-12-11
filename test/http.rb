module TomatoShrieker
  class HTTPTest < TestCase
    URL = 'https://example.com/feed.rss'.freeze

    # ⚠ 有効化しないと stub_request は何も傍受せず、実 example.com の 404 を拾って
    # 通ってしまう（#1468 で実際に踏んだ）。いまは TestCase が毎テスト有効化しているが、
    # このケースは傍受が前提なので、ここでも明示しておく。
    def setup
      WebMock.enable!
      WebMock.disable_net_connect!
    end

    def teardown
      WebMock.allow_net_connect!
      WebMock.disable!
      super
    end

    # #1500: YouTube の /feeds/videos.xml はチャンネルが生きていても間欠的に 404 を返す。
    # 恒久的な失敗として即 raise すると、一過性の揺らぎがそのまま run の失敗になる。
    def test_retries_not_found_when_enabled
      stub = stub_request(:get, URL).to_return({status: 404}, {status: 200, body: 'ok'})
      http = HTTP.new
      http.retry_not_found = true

      assert_equal('ok', http.get(URL).body)
      assert_requested(stub, times: 2)
    end

    # ⚠ 既定は再送しない。ginseng-core の「恒久的な失敗を再送しない」方針を巻き戻さない。
    # webhook の POST が返す 404 は宛先設定の誤りで、再送しても結果は変わらない (#1455)。
    def test_does_not_retry_not_found_by_default
      stub = stub_request(:get, URL).to_return({status: 404}, {status: 200, body: 'ok'})

      assert_raise(Ginseng::GatewayError) {HTTP.new.get(URL)}
      assert_requested(stub, times: 1)
    end

    # 404 だけを開ける。401 / 403 まで再送すると、待ち時間とログが retry_limit 倍になる
    def test_retry_not_found_does_not_widen_other_4xx
      stub = stub_request(:get, URL).to_return({status: 403}, {status: 200, body: 'ok'})
      http = HTTP.new
      http.retry_not_found = true

      assert_raise(Ginseng::GatewayError) {http.get(URL)}
      assert_requested(stub, times: 1)
    end

    # 5xx は既定でも再送する（この振る舞いを壊していないこと）
    def test_retries_server_error_by_default
      stub = stub_request(:get, URL).to_return({status: 500}, {status: 200, body: 'ok'})

      assert_equal('ok', HTTP.new.get(URL).body)
      assert_requested(stub, times: 2)
    end

    # 再送しても直らなければ最後は raise する
    def test_gives_up_after_retry_limit
      stub = stub_request(:get, URL).to_return(status: 404)
      http = HTTP.new
      http.retry_not_found = true

      assert_raise(Ginseng::GatewayError) {http.get(URL)}
      assert_requested(stub, times: http.retry_limit)
    end

    # 取得側だけを開ける。FeedSource が opt-in していること
    def test_feed_source_enables_retry_not_found
      source = FeedSource.new({'id' => '__test_http__', 'source' => {'feed' => URL}})

      assert_true(source.instance_variable_get(:@http).retry_not_found)
    end

    # 宛先への POST は開けない。ここが true になったら #1455 の再来
    def test_webhook_shrieker_does_not_retry_not_found
      shrieker = WebhookShrieker.new('https://example.com/hook')

      assert_not_equal(true, shrieker.instance_variable_get(:@http).retry_not_found)
    end

    # #1688: 運用者の設定した取得元は、LAN 内のホストでも取れる（初段は検証しない）
    def test_get_configured_allows_internal_origin
      url = 'http://cleaner.example.local:3000/feed'
      stub_request(:get, url).to_return(status: 200, body: 'ok')

      assert_equal('ok', HTTP.new.get_configured(url).body)
    end

    # #1688: 同じホストへのリダイレクトは初段と同じ扱いで追う
    def test_get_configured_follows_same_host_redirect
      stub_request(:get, URL).to_return(status: 301, headers: {'Location' => 'https://example.com/moved.rss'})
      stub_request(:get, 'https://example.com/moved.rss').to_return(status: 200, body: 'ok')

      assert_equal('ok', HTTP.new.get_configured(URL).body)
    end

    # #1688: 別のホストへのリダイレクトで内部を指されたら、そこへは GET しない
    def test_get_configured_rejects_redirect_to_internal_host
      stub_request(:get, URL).to_return(status: 302, headers: {'Location' => 'http://127.0.0.1/admin'})
      internal = stub_request(:get, 'http://127.0.0.1/admin').to_return(status: 200, body: 'secret')

      assert_raise(Ginseng::GatewayError) {HTTP.new.get_configured(URL)}
      assert_not_requested(internal)
    end

    # #1839: 読めない URL は `GatewayError` に包み、メッセージに URL の部品を出さない。
    def test_get_configured_wraps_unreadable_uri
      [
        'https://us\\er:SECRET@example.com/x',
        'https://user:SECRET@[example.com]/x',
        'https://user:SECRET@example.com:99999/x',
      ].each do |url|
        error = assert_raise(Ginseng::GatewayError) {HTTP.new.get_configured(url)}

        assert_not_includes(error.message, 'SECRET', url)
        assert_not_includes(error.message, 'example.com', url)
        assert_not_includes(error.message, 'us\\er', url)
      end
    end

    # #1781: 上限を超える本文はパーサに渡す前に止める。上限の内側は本文を返す（7.1.1 の `to_s`）。
    def test_get_configured_stops_at_max_bytes
      original = HTTP.method(:max_bytes)
      HTTP.define_singleton_method(:max_bytes) {16}
      stub_request(:get, URL).to_return(status: 200, body: 'x' * 17)

      assert_raise(Ginseng::TooLargeError) {HTTP.new.get_configured(URL)}

      stub_request(:get, URL).to_return(status: 200, body: 'x' * 16)

      assert_equal('x' * 16, HTTP.new.get_configured(URL).to_s)
    ensure
      HTTP.define_singleton_method(:max_bytes, original)
    end

    def test_max_bytes_is_configured
      assert_kind_of(Integer, HTTP.max_bytes)
      assert_predicate(HTTP.max_bytes, :positive?)
    end

    # #1688: 初段以外のホストは PublicHost の判定に委ねる（大文字小文字は区別しない）
    def test_configured_host_validator
      public_host = ->(host) {host == 'public.example' ? '203.0.113.1' : nil}
      validator = HTTP.configured_host_validator('http://Example.COM/feed', public_host:)

      assert_true(validator.call('example.com', uri: Ginseng::URI.parse('http://example.com/moved')))
      assert_equal('203.0.113.1', validator.call('public.example', uri: Ginseng::URI.parse('https://public.example/')))
      assert_nil(validator.call('internal.example', uri: Ginseng::URI.parse('https://internal.example/')))
    end

    # #1800: 同じホストでも、通すのは同じ口と http → https の引き上げだけ。
    # 別のポート・https → http は PublicHost に掛ける（ここでは内部扱い＝ nil）。1 行に 1 系統。
    def test_configured_host_validator_allows_https_upgrade
      validator = HTTP.configured_host_validator('http://example.com/feed', public_host: ->(_host) {})

      assert_true(validator.call('example.com', uri: Ginseng::URI.parse('https://example.com/feed')))
    end

    def test_configured_host_validator_rejects_other_port
      validator = HTTP.configured_host_validator('https://example.com/feed', public_host: ->(_host) {})

      assert_nil(validator.call('example.com', uri: Ginseng::URI.parse('https://example.com:8443/feed')))
    end

    def test_configured_host_validator_rejects_https_downgrade
      validator = HTTP.configured_host_validator('https://example.com/feed', public_host: ->(_host) {})

      assert_nil(validator.call('example.com', uri: Ginseng::URI.parse('http://example.com/feed')))
    end

    def test_configured_host_validator_keeps_lan_origin_port
      validator = HTTP.configured_host_validator('http://scylla.example.local:3000/clean', public_host: ->(_host) {})

      assert_true(validator.call('scylla.example.local', uri: Ginseng::URI.parse('http://scylla.example.local:3000/other')))
      assert_nil(validator.call('scylla.example.local', uri: Ginseng::URI.parse('http://scylla.example.local:22/')))
    end

    # #1800: ginseng-core が実際に URI を渡してくること（`uri:` の宣言が効いている）。
    # 同じホストの別ポートへのリダイレクトは、内部ホストなら要求を出さずに拒否する。
    def test_feed_source_rejects_redirect_to_other_port_of_internal_origin
      stub_request(:get, 'http://127.0.0.1:8080/feed.rss')
        .to_return(status: 302, headers: {'Location' => 'http://127.0.0.1:9999/secret'})
      internal = stub_request(:get, 'http://127.0.0.1:9999/secret')
      source = FeedSource.new({'id' => '__test_http__', 'source' => {'feed' => 'http://127.0.0.1:8080/feed.rss'}})

      error = assert_raise(Ginseng::GatewayError) {source.feedjira}
      assert_not_requested(internal)
      assert_equal(:rejected_host, error.rejection)
    end

    # #1688: FeedSource の取得がこの経路を通ること
    def test_feed_source_rejects_redirect_to_internal_host
      internal = stub_redirect_to_internal
      source = FeedSource.new({'id' => '__test_http__', 'source' => {'feed' => URL}})

      error = assert_raise(Ginseng::GatewayError) {source.feedjira}
      assert_not_requested(internal)
      # #1807: `Invalid feed` で包み直しても、拒否の理由（ginseng-core 7.1.0）を落とさない
      assert_equal(:rejected_host, error.rejection)
      assert_equal('rejected_host', source.send(:run_error_sentry_options, error)[:tags][:reason])
    end

    # #1688: IcalendarSource の取得がこの経路を通ること
    def test_icalendar_source_rejects_redirect_to_internal_host
      internal = stub_redirect_to_internal
      source = IcalendarSource.new({'id' => '__test_http__', 'source' => {'calendar' => URL}})

      assert_raise(Ginseng::GatewayError) {source.ical}
      assert_not_requested(internal)
    end

    private

    # ⚠ IcalendarSource は URL に `t=` を足すので、クエリ付きでも当たる形で受ける。
    def stub_redirect_to_internal
      stub_request(:get, %r{\Ahttps://example\.com/feed\.rss})
        .to_return(status: 302, headers: {'Location' => 'http://127.0.0.1/admin'})
      return stub_request(:get, 'http://127.0.0.1/admin').to_return(status: 200, body: 'secret')
    end
  end
end
