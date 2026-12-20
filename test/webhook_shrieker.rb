module TomatoShrieker
  class WebhookShriekerTest < TestCase
    def disable?
      return true if Source.all.none? {|s| s.test? && s.webhook?}
      return super
    end

    def test_exec
      Source.all.select(&:test?).select(&:webhook?).each do |source|
        source.clear
        assert_nothing_raised {source.exec}
      end
    end

    def test_templates
      Source.all.select(&:test?).select(&:webhook?).each do |source|
        assert_kind_of(Hash, source.templates)
        assert_kind_of(Template, source.templates[:default])
      end
    end
  end

  # ⚠ 宛先を持つテスト用ソースが無くても走らせるので、`disable?` を持つ上のクラスと分ける。
  class WebhookShriekerBodyTest < TestCase
    FEED = 'https://feed.example.test/mention.rss'.freeze
    MENTIONS = [
      '&amp;lt;!channel&amp;gt;',
      '&amp;lt;!here|here&amp;gt;',
      '&amp;lt;!EVERYONE&amp;gt;',
      '&amp;lt;!group&amp;gt;',
      '&amp;lt;!subteam^S1&amp;gt;',
    ].freeze
    PATTERNS = ['html', 'fedi', 'mastodon'].product(['title', 'summary_with_title']).freeze

    # 🔴 #1845: フィードの二重エンコードが `<!channel>` に戻っても、Slack の通知にならない形で送る。
    # ⚠ フィードの取得からテンプレートまで本物を通す（無毒化の口を変えても穴が開かないことを見る）。
    def test_group_mentions_in_entry_are_defused
      MENTIONS.each do |mention|
        PATTERNS.each do |sanitize, template|
          text = feed_text(mention, sanitize:, template:)

          assert_not_match(/<!/, text, "#{sanitize} / #{template}: #{mention}")
          assert_match(/< !/, text, "#{sanitize} / #{template}: #{mention}")
        end
      end
    end

    # ⚠ 通知にならない `<` は崩さない。
    def test_other_angle_brackets_are_kept
      text = feed_text('1 &amp;lt; 2 &amp;lt;!-- x &amp;lt;@U1', sanitize: 'html', template: 'title')

      assert_include(text, '1 < 2 <!-- x <@U1')
    end

    # ⚠ 運用者が定型文に書いたものは意図なので、そのまま送る。
    def test_group_mentions_in_static_text_are_kept
      source = TextSource.new(
        'id' => '__test_webhook_body__',
        'source' => {'text' => '<!channel> 定例です'},
        'dest' => {'hooks' => ['https://hooks.example.test/x']},
      )

      assert_include(build_text(source.create_template), '<!channel> 定例です')
    end

    def feed_text(title, sanitize:, template:)
      stub_request(:get, FEED).to_return(body: <<~XML)
        <?xml version="1.0"?><rss version="2.0"><channel><title>t</title><item>
        <title>#{title}</title><description>#{title}</description><link>https://feed.example.test/1</link>
        <pubDate>Sun, 20 Dec 2026 00:00:00 +0900</pubDate></item></channel></rss>
      XML
      source = FeedSource.new(
        'id' => '__test_webhook_body__',
        'source' => {'feed' => FEED},
        'dest' => {'hooks' => ['https://hooks.example.test/x'], 'prefix' => 'P',
                   'sanitize' => sanitize, 'template' => template},
      )
      parser = EntryParser.new(source.entries.first)
      parser.feed = source
      entry = Entry.new
      entry.values.merge!(parser.parse)
      entry.feed = source
      return build_text(entry.create_template)
    end

    def build_text(template)
      return WebhookShrieker.create('https://hooks.example.test/x').build_body({template:})[:text]
    end
  end
end
