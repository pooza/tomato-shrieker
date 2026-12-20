module TomatoShrieker
  # #1666: 添付（フィードの enclosure ＝ 第三者が書ける URL）の扱い。
  #
  # ⚠ 直接経路（Mastodon / Misskey）のテスト用ソースは手元にも CI にも無いので、
  # ソースを介さず Shrieker を直に組み立てる（`disable?` を持たない）。
  class RemoteAttachmentTest < TestCase
    INTERNAL = [
      'http://127.0.0.1/a.png',
      'http://169.254.169.254/latest/meta-data/',
      'http://localhost/a.png',
    ].freeze

    MIXED = ['good1', 'bad', 'good2'].freeze

    # ⚠ `spoiler_text` と `id` だけを持つ、ソースの代役。
    FakeSource = Struct.new(:id, :spoiler_text)

    # ⚠ Shrieker が触るのは `[]=`・`to_s`・`source` だけ。
    class FakeTemplate < Hash
      def source
        return FakeSource.new('__remote_attachment__', nil)
      end

      def to_s
        return 'body text'
      end
    end

    def shriekers
      return [
        MastodonShrieker.new('https://mstdn.example.com', 'token'),
        MisskeyShrieker.new('https://misskey.example.com', 'token'),
      ]
    end

    # 🔴 内部ホストを指す添付は、**要求を 1 本も出さずに**落ちる。
    # ⚠ gem の既定（ginseng-fediverse 6.0.0）に頼っているので、版を戻すとここが赤くなる。
    def test_internal_hosts_are_dropped_without_request
      shriekers.each do |shrieker|
        attachments = INTERNAL.map {|v| {image_url: v}}

        assert_empty(shrieker.upload_attachments(attachments), shrieker.class.to_s)
      end
      assert_not_requested(:any, /.*/)
    end

    # 取れた添付は残し、取れなかったものだけを落とす（順序も保つ）。
    def test_keeps_uploaded_attachments
      shriekers.each do |shrieker|
        shrieker.define_singleton_method(:upload_remote_resource) do |url, _params = {}|
          raise Ginseng::GatewayError, "Rejected host '#{url}'" if url.include?('bad')
          next "id:#{url}"
        end
        ids = shrieker.upload_attachments(MIXED.map {|v| {image_url: v}})

        assert_equal(['id:good1', 'id:good2'], ids, shrieker.class.to_s)
      end
    end

    # 🔴 **4.15.0 リリース前レビュー: 読めない `Location` の全文をログに出さない。**
    # ⚠ 読めない URL はログのマスクが素通しにする。ginseng-core が `GatewayError` に包んで伏せるので（#1849）、
    # gem の本物の経路（リダイレクト）を通して確かめる。
    def test_dropped_log_does_not_leak_unparsable_location
      ['https://[::1/a?token=SECRET', 'https://cdn.example.com:99999/a?token=SECRET'].each do |location|
        stub_request(:get, 'https://cdn.example.com/a.png?sig=QUERY')
          .to_return(status: 302, headers: {'Location' => location})
        shriekers.each do |shrieker|
          logged = []
          fake = Object.new
          fake.define_singleton_method(:warn) {|values| logged.push(values)}
          shrieker.define_singleton_method(:logger) {fake}
          shrieker.define_singleton_method(:remote_resource_host_validator) {->(_host) {true}}

          assert_empty(shrieker.upload_attachments([{image_url: 'https://cdn.example.com/a.png?sig=QUERY'}]))
          assert_equal(1, logged.size, location)
          assert_match(/\AGinseng::GatewayError/, logged.first[:error], location)
          assert_equal('cdn.example.com', logged.first[:host])
          assert_not_include(logged.first.to_s, 'SECRET')
          assert_not_include(logged.first.to_s, 'QUERY')
        end
      end
    end

    # 🔴 4.24.0 リリース前レビュー: `GatewayError` に包まれない `Location` でも、投稿ごと落とさない。
    def test_unwrapped_location_is_dropped
      ['mailto:SECRET', "https://cdn.example.com/\xff?token=SECRET"].each do |location|
        stub_request(:get, 'https://cdn.example.com/a.png')
          .to_return(status: 302, headers: {'Location' => location})
        shriekers.each do |shrieker|
          logged = []
          fake = Object.new
          fake.define_singleton_method(:warn) {|values| logged.push(values)}
          shrieker.define_singleton_method(:logger) {fake}
          shrieker.define_singleton_method(:remote_resource_host_validator) {->(_host) {true}}

          assert_empty(shrieker.upload_attachments([{image_url: 'https://cdn.example.com/a.png'}]))
          assert_equal(1, logged.size)
          assert_not_include(logged.first.to_s, 'SECRET')
        end
      end
    end

    # #1687: 読めない URL（`Addressable`）も投稿ごと落とさない。URL はログに残さない。
    def test_unparsable_url_is_dropped
      shriekers.each do |shrieker|
        logged = []
        fake = Object.new
        fake.define_singleton_method(:warn) {|values| logged.push(values)}
        shrieker.define_singleton_method(:logger) {fake}

        assert_empty(shrieker.upload_attachments([{image_url: 'http://exa mple.com/?token=SECRET'}]))
        assert_nil(logged.first[:host])
        # ⚠ ginseng-core 7.1.2 から、読めない URL も `GatewayError` に包まれる（pooza/ginseng-core#770）。
        assert_match(/\AGinseng::GatewayError\b/, logged.first[:error])
        assert_not_include(logged.first.to_s, 'SECRET')
      end
    end

    # #1687: 落ちた添付は warn だけでなく Sentry へも残す。
    def test_dropped_attachment_goes_to_sentry
      captured = []
      shrieker = shriekers.first
      with_sentry_stub(captured) {shrieker.upload_attachments([{image_url: 'http://127.0.0.1/a.png'}])}

      assert_equal('attachment dropped', captured.first[:message])
      assert_equal(:warning, captured.first[:level])
    end

    # ⚠ ほかの失敗は `Package.error_message` を通す（クラス名つき）。
    def test_dropped_log_carries_error_class
      shrieker = shriekers.first
      logged = []
      fake = Object.new
      fake.define_singleton_method(:warn) {|values| logged.push(values)}
      shrieker.define_singleton_method(:logger) {fake}
      shrieker.upload_attachments([{image_url: 'http://127.0.0.1/a.png'}])

      assert_match(/\AGinseng::GatewayError: Rejected host/, logged.first[:error])
    end

    # #1814: ginseng-fediverse 10.0.0 から、受信が上限（既定 256 MiB）を超えると
    # `Ginseng::TooLargeError`（`GatewayError` の子）が上がる。添付だけ落とし、投稿先へは上げない。
    # ⚠ 上限を 16 バイトに縮め、検証は素通しにして（example.com を解決しに行かない）gem の本物の経路を通す。
    def test_too_large_attachment_is_dropped
      stub_request(:get, 'https://cdn.example.com/large.png')
        .to_return(status: 200, body: 'x' * 1024, headers: {'Content-Type' => 'image/png'})
      shriekers.each do |shrieker|
        logged = []
        fake = Object.new
        fake.define_singleton_method(:warn) {|values| logged.push(values)}
        shrieker.define_singleton_method(:logger) {fake}
        shrieker.define_singleton_method(:remote_resource_max_bytes) {16}
        shrieker.define_singleton_method(:remote_resource_host_validator) {->(_host) {true}}

        assert_empty(shrieker.upload_attachments([{image_url: 'https://cdn.example.com/large.png'}]))
        assert_equal('cdn.example.com', logged.first[:host], shrieker.class.to_s)
        assert_match(/\AGinseng::TooLargeError/, logged.first[:error], shrieker.class.to_s)
      end
      assert_not_requested(:post, /mstdn\.example\.com|misskey\.example\.com/)
    end

    # #1832: 受信の上限は Mastodon の動画の上限（99 MiB）。gem の既定（256 MiB）より下げる。
    def test_max_bytes_is_mastodon_video_limit
      shriekers.each do |shrieker|
        assert_equal(99 * 1024 * 1024, shrieker.remote_resource_max_bytes, shrieker.class.to_s)
      end
    end

    # ⚠ 握るのは「取れない・上げられない」だけ。実装の誤りまで握らない。
    def test_does_not_swallow_unexpected_errors
      shriekers.each do |shrieker|
        shrieker.define_singleton_method(:upload_remote_resource) do |_url, _params = {}|
          raise NoMethodError, 'bug'
        end

        assert_raise(NoMethodError) {shrieker.upload_attachments([{image_url: 'x'}])}
      end
    end

    # 🔴 添付が全部落ちても、**本文は投稿する**（添付の失敗で投稿ごと落とさない）。
    def test_exec_posts_body_when_attachments_are_dropped
      toot = stub_request(:post, 'https://mstdn.example.com/api/v1/statuses')
        .with {|req| req.body.include?('body text')}
        .to_return(status: 200, body: {id: '1'}.to_json, headers: {'Content-Type' => 'application/json'})
      note = stub_request(:post, 'https://misskey.example.com/api/notes/create')
        .with {|req| req.body.include?('body text')}
        .to_return(status: 200, body: {createdNote: {id: '1'}}.to_json, headers: {'Content-Type' => 'application/json'})

      shriekers.each do |shrieker|
        shrieker.exec(
          template: FakeTemplate.new,
          visibility: 'public',
          attachments: INTERNAL.map {|v| {image_url: v}},
        )
      end

      assert_requested(toot, times: 1)
      assert_requested(note, times: 1)
      assert_not_requested(:any, /127\.0\.0\.1|169\.254|localhost/)
    end
  end
end
