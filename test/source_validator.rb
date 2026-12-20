module TomatoShrieker
  class SourceValidatorTest < TestCase
    HOOKS = {'hooks' => ['https://mastodon.example.com/webhook/x']}.freeze

    # #1781: 正規表現として読めない keyword を弾く。メッセージに値を入れない。
    def test_unreadable_keyword
      ['keyword', 'negative_keyword'].each do |key|
        errors = SourceValidator.validate('source' => {'feed' => 'https://example.com/f', key => '(secretish'}, 'dest' => HOOKS)

        assert_equal(["/source/#{key}: 正規表現として読めません"], errors)
      end

      assert_empty(SourceValidator.validate('source' => {'feed' => 'https://example.com/f', 'keyword' => '(a|b)'}, 'dest' => HOOKS))
    end

    # #1832: keyword を読まないクラス（CommandSource・TextSource）では見ない。読むクラスは継承も含めて見る。
    def test_unreadable_keyword_only_for_filterable_class
      [{'command' => ['echo']}, {'text' => 'a'}].each do |source|
        errors = SourceValidator.validate('source' => source.merge('keyword' => '('), 'dest' => HOOKS)

        assert_false(errors.any? {|v| v.include?('正規表現として読めません')}, source.to_json)
      end
      [{'news' => {'phrase' => 'a'}}, {'ical' => 'https://example.com/a.ics'}].each do |source|
        errors = SourceValidator.validate('source' => source.merge('keyword' => '('), 'dest' => HOOKS)

        assert_true(errors.any? {|v| v.include?('正規表現として読めません')}, source.to_json)
      end
    end

    # #1781: 負の days（永久に何も出さない）を弾く。0（当日だけ）は通す。
    def test_days
      ical = ->(days) {SourceValidator.validate('source' => {'ical' => 'https://example.com/a.ics', 'days' => days}, 'dest' => HOOKS)}

      assert_empty(ical.call(0))
      assert_not_empty(ical.call(-1))
    end

    # #1781: `/monitor/tolerance` の文字列は duration 形式に限る（silence_tolerance と同じ）。
    def test_tolerance
      feed = ->(value) {SourceValidator.validate('source' => {'feed' => 'https://example.com/f'}, 'dest' => HOOKS, 'monitor' => {'tolerance' => value})}

      ['10m', 600, nil].each {|value| assert_empty(feed.call(value), value.inspect)}
      ['*/10 * * * *', '10 minutes', 0].each {|value| assert_not_empty(feed.call(value), value.inspect)}
    end

    # #1832: 0 の長さは文字列でも NG（整数の 0 と揃える・`/schedule/retry/interval` と同じ）。
    def test_zero_duration_string_is_ng
      # ⚠ 1 秒未満も NG（#1849）。読む側（`Source#parse_duration`）が `to_i` で 0 に切り捨てる。
      zeros = ['0s', '0', '0.0m', '0d0h', '0.5s', '0.5', '0.25s']
      others = ['1.5s', '1', '10', '10m', '0.5m', '0.05m', '1d0h', '0d1h']
      ['tolerance', 'silence_tolerance'].each do |key|
        feed = ->(value) {SourceValidator.validate('source' => {'feed' => 'https://example.com/f'}, 'dest' => HOOKS, 'monitor' => {key => value})}

        zeros.each {|value| assert_not_empty(feed.call(value), "#{key}: #{value}")}
        others.each {|value| assert_empty(feed.call(value).grep(/regex/), "#{key}: #{value}")}
      end
    end

    # ⚠ コマンドの締切は 0 で締切なし（#1703）なので、文字列の 0 も通す（#1844 の Codex P2）。
    def test_zero_command_timeout_string_is_ok
      ['0', '0s', 0].each do |value|
        [
          {'command' => ['echo'], 'timeout' => value},
          {'ical' => {'command' => ['echo'], 'timeout' => value}},
        ].each do |source|
          assert_empty(schema_errors('source' => source, 'dest' => HOOKS), source.to_json)
        end
      end
    end

    # #1781: pattern 違反の指摘に設定値を載せない（json-schema は値をそのまま入れる）。
    def test_pattern_error_hides_value
      errors = SourceValidator.validate('source' => {'feed' => 'https://example.com/f'}, 'dest' => HOOKS,
        'monitor' => {'silence_tolerance' => 'token=AbCdEf123456'})

      assert_not_empty(errors)
      errors.each {|error| assert_not_include(error, 'AbCdEf123456')}
    end

    def test_valid_feed
      assert_empty(SourceValidator.validate(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => ['https://mastodon.example.com/webhook/x'], 'tags' => ['a']},
      ))
    end

    def test_valid_full
      assert_true(SourceValidator.valid?(
        'disable' => true,
        'test' => false,
        'keep' => {'years' => 50},
        'schedule' => {'cron' => '0 0 * * *', 'remind' => {'enable' => true}},
        'source' => {'ical' => 'https://example.com/c.ics'},
        'dest' => {
          'sanitize' => 'html',
          'mastodon' => {'url' => 'https://example.com', 'token' => 't'},
          'tags' => ['a', 'b'],
        },
      ))
    end

    # #1775: `/dest/sanitize` は fedi / mastodon / html。綴り違いは弾く。
    def test_sanitize_modes
      ['fedi', 'mastodon', 'html'].each do |mode|
        assert_empty(SourceValidator.validate(
          'source' => {'feed' => 'https://example.com/feed'},
          'dest' => {'hooks' => ['https://example.com/x'], 'sanitize' => mode},
        ))
      end

      assert_not_empty(SourceValidator.validate(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => ['https://example.com/x'], 'sanitize' => 'mstdn'},
      ))
    end

    # #1766: `/enclosure/*`（本文の `<img>` から添付を拾う Nitter 前提の設定）は廃止した。残っていれば NG。
    def test_enclosure_removed
      assert_not_empty(SourceValidator.validate(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'enclosure' => {'enable' => true},
      ))
    end

    # #1691: `source.ical` は URL のほか、コマンド（標準出力を iCalendar として読む）も書ける。
    def test_valid_ical_command
      ical = {'command' => ['bin/anniv.rb', '--ics', 'character'], 'dir' => '/tmp', 'env' => {'A' => 'b'}}

      assert_empty(SourceValidator.validate(
        'source' => {'ical' => ical, 'days' => 3},
        'dest' => {'hooks' => ['https://example.com/x'], 'sanitize' => 'html'},
      ))
      assert_empty(SourceValidator.validate(
        'source' => {'ical' => {'command' => 'bin/anniv.rb --ics character'}},
        'dest' => {'hooks' => ['https://example.com/x']},
      ))
    end

    # ⚠ `command` の無い `ical:`（`dir` だけ・綴り違い）は、どのクラスにもマッチしない。
    def test_invalid_ical_command
      [
        {'dir' => '/tmp'}, {'comand' => ['a']}, {'command' => ['a'], 'delimiter' => '='},
        # #1692 の Codex P2: 空の command は判別キーにマッチするのに、走らせるものが無い。
        {'command' => ''}, {'command' => '  '}, {'command' => []}
      ].each do |ical|
        assert_not_empty(SourceValidator.validate(
          'source' => {'ical' => ical},
          'dest' => {'hooks' => ['https://example.com/x']},
        ), ical.to_json)
      end
    end

    # 🔴 **#1488: 配信先の無い定義への指摘は 1 行。**
    #
    # ⚠ 以前は json-schema の `anyOf` の内訳がそのまま出て、1 件あたり 20 行、しかも先頭が
    # 「`disable` が必須です」という誤誘導だった。
    def test_no_dest_message_is_one_line
      [{'tags' => ['a']}, {}].each do |dest|
        errors = SourceValidator.validate('source' => {'feed' => 'https://example.com/f'}, 'dest' => dest)

        assert_equal([SourceValidator::NO_DEST_MESSAGE], errors, dest.to_json)
      end
    end

    # ⚠ 他の指摘と同時に出ても、それぞれ 1 行。
    def test_no_dest_message_with_other_errors
      errors = SourceValidator.validate(
        'source' => {'feed' => 'https://example.com/f'}, 'dest' => {}, 'bogus' => 1,
      )

      assert_equal(2, errors.size)
      assert_include(errors, SourceValidator::NO_DEST_MESSAGE)
      assert_true(errors.any? {|v| v.include?('bogus')})
      assert_true(errors.none? {|v| v.include?("\n")})
    end

    # ⚠ `disable: true` は配信先が無くてよい（死蔵定義）。定型文を出さない。
    def test_no_dest_message_not_for_disabled
      assert_empty(SourceValidator.validate(
        'disable' => true, 'source' => {'feed' => 'https://example.com/f'}, 'dest' => {},
      ))
    end

    # 🔴 **#1488: `oneOf` の指摘（`/dest/hooks` の要素・`/source/ical`）も 1 行。**
    # ⚠ どのプロパティか・なぜ合わないかは残す。
    def test_one_of_message_is_one_line
      dest = {'hooks' => ['https://example.com/x']}
      {
        {'source' => {'feed' => 'https://example.com/f'}, 'dest' => {'hooks' => ['nope']}} => '#/dest/hooks/0',
        {'source' => {'ical' => 'nope'}, 'dest' => dest} => '#/source/ical',
      }.each do |params, property|
        errors = SourceValidator.validate(params).reject {|v| v.start_with?('/source:')}

        assert_equal(1, errors.size, params.to_json)
        assert_not_include(errors.first, "\n")
        assert_include(errors.first, property)
        assert_include(errors.first, 'must be an absolute URI')
        assert_not_include(errors.first, 'oneOf #')
        assert_not_include(errors.first, 'schema specific errors')
      end
    end

    # 🔴 **#1697 の Codex P2: 分岐の中で、下のプロパティが落ちたときはその名前を残す。**
    # ⚠ 落とすと 1 行目の `#/source/ical` しか残らず、どこを直すかが分からない。2 か所あれば
    # 2 つとも出る（同じ文面として 1 つに潰れない）。
    def test_one_of_message_keeps_nested_property
      ical = {'command' => ['a'], 'env' => {'A' => 1, 'B' => 2}}
      errors = SourceValidator.validate(
        'source' => {'ical' => ical}, 'dest' => {'hooks' => ['https://example.com/x']},
      )

      assert_equal(1, errors.size)
      assert_not_include(errors.first, "\n")
      assert_include(errors.first, "'#/source/ical/env/A'")
      assert_include(errors.first, "'#/source/ical/env/B'")
    end

    # ⚠ 分岐を持たない指摘は、末尾の `in schema <uuid>` を落とすだけでそのまま。
    def test_plain_message_is_kept
      errors = SourceValidator.validate(
        'source' => {'feed' => 'https://example.com/f'}, 'dest' => {'hooks' => []},
      )

      assert_equal(["The property '#/dest/hooks' did not contain a minimum number of items 1"], errors)
    end

    # 🔴 **#1461: `format: uri` が URL でないものを弾くこと。**
    #
    # ⚠ json-schema gem の `uri` は相対参照を許すので、以前は `not a uri with spaces` も
    # `example.com` も通っていた。絶対 URI（スキーム必須）を要求するのは ginseng-core
    # （1.18.0・pooza/ginseng-core#516）の側。⚠⚠ **こちらのスキーマには何も書いていない**ので、
    # 上流の読み込み方が変わると黙って素通しに戻る。CI は常に最新の ginseng で走るので、
    # ここで受ける。
    def test_invalid_uri_is_ng
      dest = {'hooks' => ['https://example.com/x']}

      [
        {'feed' => 'not a uri with spaces'}, {'feed' => 'example.com'}, {'feed' => ''},
        {'url' => '/feed.xml'}, {'calendar' => 'example.com/a.ics'}, {'ical' => 'example.com/a.ics'},
        {'news' => {'url' => 'news.google.com/rss'}},
        {'news' => {'phrase' => 'a', 'cleaner' => {'url' => 'cleaner.example.test/clean'}}}
      ].each do |source|
        assert_not_empty(schema_errors('source' => source, 'dest' => dest), source.to_json)
      end
      [['also not uri'], [{'url' => 'example.com/hook'}]].each do |hooks|
        params = {'source' => {'feed' => 'https://example.com/feed'}, 'dest' => {'hooks' => hooks}}

        assert_not_empty(schema_errors(params), hooks.to_json)
      end
    end

    # 🔴 **#1839: `scheme://` の無い URL を弾くこと。**`format: uri` だけでは、スキームの書き忘れ
    # （`localhost:3000/clean` は `localhost` というスキームの絶対 URI）も、スラッシュの書き忘れ
    # （`https:SECRET@host/x`）も通る。後者は userinfo がログのマスクを素通りする。
    # ⚠ 指摘の行に値を出さないこと（資格情報が端末に出る）。
    def test_uri_without_double_slash_is_ng
      dest = {'hooks' => ['https://example.com/x']}

      [
        {'news' => {'phrase' => 'a', 'cleaner' => {'url' => 'localhost:3000/clean'}}},
        {'feed' => 'https:SECRET@example.com/feed'},
        {'ical' => 'webcal:example.com/a.ics'},
        # ⚠ `^` だと 2 行目の正しい URL で通っていた（4.23.0 リリース前レビュー）。
        {'feed' => "https:SECRET@example.com/feed\nhttps://example.com/feed"},
      ].each do |source|
        errors = SourceValidator.validate('source' => source, 'dest' => dest)

        assert_not_empty(errors, source.to_json)
        errors.each {|v| assert_not_includes(v, 'SECRET')}
      end
      errors = SourceValidator.validate(
        'source' => {'feed' => 'https://example.com/f'}, 'dest' => {'hooks' => ['https:SECRET@example.com/x']},
      )

      assert_not_empty(errors)
      errors.each {|v| assert_not_includes(v, 'SECRET')}
    end

    # #1849: Nostr のリレーは WebSocket の URL だけ。
    def test_nostr_relays
      relays = lambda do |value|
        SourceValidator.validate(
          'source' => {'feed' => 'https://example.com/f'},
          'dest' => {'nostr' => {'private_key' => 'k', 'relays' => [value]}},
        )
      end

      ['wss://relay.example.com', 'ws://localhost:7000/', 'WSS://relay.example.com'].each do |value|
        assert_empty(relays.call(value), value)
      end
      ['relay.example.com', 'wss:relay.example.com', 'https://relay.example.com'].each do |value|
        assert_not_empty(relays.call(value), value)
      end
    end

    # ⚠ 過剰に弾かないこと。本番にある形（ポートつき・`.local`・エンコード済みのクエリ・
    # `webcal:`）は通す。
    def test_valid_uri_is_ok
      dest = {'hooks' => ['https://example.com/x']}

      [
        {'feed' => 'http://cleaner.example.local:3000/clean?q=%E3%83%97%E3%83%AA%E3%82%AD%E3%83%A5%E3%82%A2'},
        {'feed' => 'https://example.com/feed.xml#fragment'},
        {'ical' => 'webcal://example.com/a.ics'},
        {'calendar' => 'https://calendar.google.com/calendar/ical/a%40group.calendar.google.com/public/basic.ics'},
      ].each do |source|
        assert_empty(schema_errors('source' => source, 'dest' => dest), source.to_json)
      end
    end

    # #1461: 空の検索語は、判別キーにはマッチするのに検索語の無い URL を読みに行く。
    def test_blank_news_phrase_is_ng
      dest = {'hooks' => ['https://example.com/x']}

      # ⚠ 空白だけも同じ（#1696 の Codex P2）。`minLength` では通る。
      ['', '   ', "\t", '　'].each do |phrase|
        errors = schema_errors('source' => {'news' => {'phrase' => phrase}}, 'dest' => dest)

        assert_not_empty(errors, phrase.inspect)
      end
      assert_empty(schema_errors('source' => {'news' => {'phrase' => 'プリキュア'}}, 'dest' => dest))
    end

    # ⚠ `news: {}` や `news: {dedupe: true}` はスキーマを通るが、どのクラスにもマッチしないので
    # `startup_errors` が拾う（#1572）。スキーマに `anyOf` を重ねない。
    def test_news_without_phrase_or_url_is_unmatched
      [{}, {'dedupe' => true}].each do |news|
        errors = SourceValidator.validate(
          'source' => {'news' => news}, 'dest' => {'hooks' => ['https://example.com/x']},
        )

        assert_equal(1, errors.count {|v| v.include?('no source class matched')}, news.to_json)
      end
    end

    # スキーマだけの指摘（起動時の検査を除く）。
    def schema_errors(params)
      return JSON::Validator.fully_validate(SourceValidator.schema, params)
    end

    # 🔴 **#1462: PieFed の `host` はホスト名だけ。**
    #
    # ⚠ 接続先は常に `https://<host>`。`http://p.example.com:8080/x` と書くと `https://http` へ
    # つなぎに行き、ポートを書いても 443 のまま。以前は `validate` を通り、WARN も出なかった。
    def test_piefed_host_must_be_hostname
      [
        'http://p.example.com', 'https://p.example.com/', 'p.example.com:8080', 'p.example.com/x', '', ' ',
        # #1699 の Codex P2: ラベルごとに見る（全体の先頭と末尾だけでは通ってしまう）。
        'p.example..com', 'p.-example.com', 'p.example-.com', '.example.com', 'example.com.',
        # 4.16.0 リリース前レビュー: `^` / `$` は行頭・行末。改行を挟んだ値を通さない。
        "evil.example\np.example.com", "p.example.com\n", "\np.example.com"
      ].each do |host|
        assert_not_empty(SourceValidator.validate(piefed_params('host' => host)), host.inspect)
      end
      ['p.example.com', 'pf.korako.me', 'localhost', 'xn--eckwd4c7c.example'].each do |host|
        assert_empty(SourceValidator.validate(piefed_params('host' => host)), host)
      end
    end

    # #1462: 実装が読む `api_version` を、スキーマが NG にしていた。#1808 から gem（ginseng-piefed 0.7.0）が読む。
    def test_piefed_api_version_is_allowed
      assert_empty(SourceValidator.validate(piefed_params('api_version' => 'v3')))
      assert_equal('v3', PiefedShrieker.new(piefed_params('api_version' => 'v3').dig('dest', 'piefed')).api_version)
    end

    # ⚠ 空文字は既定へ倒れない（Ruby では真）。パスが `/api//post` になる。
    # #1808: `.` / `..` で始まる値は gem（ginseng-piefed 0.7.0）が `ConfigError` にする。スキーマも同じ形で弾く。
    def test_piefed_api_version_must_be_token
      ['', ' ', '../x', "v3\n", '.', '..', '.v3'].each do |version|
        assert_not_empty(SourceValidator.validate(piefed_params('api_version' => version)), version.inspect)
      end
      assert_empty(SourceValidator.validate(piefed_params('api_version' => 'alpha')))
    end

    # #1585: やり直しは回数（1 以上）と間隔（Rufus の duration）。
    def test_schedule_retry_schema
      base = {'source' => {'text' => 'a'}, 'dest' => {'hooks' => ['https://example.com/x']}}

      [{}, {'times' => 2}, {'times' => 10}, {'interval' => '15m'}, {'interval' => '10s'}, {'interval' => 900}, {'times' => 1, 'interval' => '1h30m'}].each do |value|
        assert_empty(schema_errors(base.merge('schedule' => {'cron' => '1 0 * * *', 'retry' => value})), value.inspect)
      end
      [{'times' => 0}, {'times' => 11}, {'interval' => '*/5 * * * *'}, {'interval' => '0s'}, {'interval' => 0}, {'limit' => 2}, true].each do |value|
        assert_not_empty(schema_errors(base.merge('schedule' => {'cron' => '1 0 * * *', 'retry' => value})), value.inspect)
      end
    end

    # #1559: `null` は種別の既定を外す。
    def test_null_opts_out_of_source_defaults
      base = {'source' => {'text' => 'a'}, 'dest' => {'hooks' => ['https://example.com/x']}}

      assert_empty(schema_errors(base.merge(
        'monitor' => {'tolerance' => nil, 'silence_tolerance' => nil, 'error_streak_threshold' => nil},
        'schedule' => {'cron' => '1 0 * * *', 'retry' => nil},
      )))
    end

    # #1703: 締切は秒（0 以上）か Rufus の duration。cron や負の数は NG。
    def test_command_timeout_schema
      dest = {'hooks' => ['https://example.com/x']}
      [600, 0, '10m', '1h30m'].each do |value|
        assert_empty(schema_errors('source' => {'command' => 'echo', 'timeout' => value}, 'dest' => dest), value.inspect)
        assert_empty(schema_errors('source' => {'ical' => {'command' => 'echo', 'timeout' => value}}, 'dest' => dest))
      end
      [-1, '*/5 * * * *', 'ten minutes'].each do |value|
        assert_not_empty(schema_errors('source' => {'command' => 'echo', 'timeout' => value}, 'dest' => dest), value.inspect)
        assert_not_empty(schema_errors('source' => {'ical' => {'command' => 'echo', 'timeout' => value}}, 'dest' => dest))
      end
    end

    # 4.16.0 リリース前レビュー: 空の `/source/command` も、`/source/ical/command` と同じく NG。
    # ⚠ 4.16.0 から、空のコマンドは実行時にも error になる（以前は `sh -c ''` で無出力の success）。
    def test_blank_command_is_ng
      dest = {'hooks' => ['https://example.com/x']}
      # ⚠ 配列は先頭（実行するもの）を見る（#1702 の Codex P2）。`pattern` は文字列にしか効かない。
      ['', '  ', [], [''], ['   '], ['', 'echo']].each do |command|
        errors = schema_errors('source' => {'command' => command}, 'dest' => dest)

        assert_not_empty(errors, command.inspect)
        errors = schema_errors('source' => {'ical' => {'command' => command}}, 'dest' => dest)

        assert_not_empty(errors, "ical: #{command.inspect}")
      end
      assert_empty(schema_errors('source' => {'command' => ['echo', '', ' ']}, 'dest' => dest))
      assert_empty(schema_errors('source' => {'ical' => {'command' => ['cat', 'a.ics']}}, 'dest' => dest))
      # ⚠ 文字列以外の要素は今までどおり NG。
      assert_not_empty(schema_errors('source' => {'command' => ['echo', 1]}, 'dest' => dest))
      assert_empty(schema_errors('source' => {'command' => ['echo', 'a']}, 'dest' => dest))
      assert_empty(schema_errors('source' => {'command' => 'echo a | cat'}, 'dest' => dest))
    end

    def piefed_params(piefed = {})
      base = {'host' => 'p.example.com', 'user_id' => 'u', 'password' => 'p', 'community_id' => 1}
      return {'source' => {'feed' => 'https://example.com/f'}, 'dest' => {'piefed' => base.merge(piefed)}}
    end

    def test_valid_hook_hash
      assert_true(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => [{'url' => 'https://example.com/webhook', 'channel' => '#a'}]},
      ))
    end

    # 🔴 **#1570: 起動なら倒れる cron を NG にすること。**
    #
    # ⚠ **これがスキーマを通っていたのが本番事故の入口。**`cron` は `type: string` しか
    # 見ていないので、2026-09-05 に `*` がシェルの glob で展開された 338 文字が
    # そのまま通り、次の起動で `register_all` が倒れて全ソースが 50 秒止まった。
    def test_invalid_cron_is_ng
      errors = SourceValidator.validate(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'schedule' => {'cron' => '17,47 CLAUDE.md Gemfile Gemfile.lock README.md'},
      )

      assert_not_empty(errors)
      assert_true(errors.any? {|v| v.start_with?('/schedule/cron:')}, errors.inspect)
    end

    def test_valid_cron_passes
      assert_empty(schedule_errors('schedule' => {'cron' => '17,47 * * * *'}))
    end

    def test_invalid_every_is_ng
      errors = schedule_errors('schedule' => {'every' => '5x'})

      assert_true(errors.any? {|v| v.start_with?('/schedule/every:')}, errors.inspect)
    end

    # ⚠ **キーと値の取り違えを見逃さないこと。**総称の `Rufus::Scheduler.parse` は
    # cron 文字列も `Fugit::Cron` として通すので、`every` に cron を書いても素通りする。
    # `register` と同じパーサ（`parse_duration`）で引いていれば弾ける。
    def test_cron_string_in_every_is_ng
      errors = schedule_errors('schedule' => {'every' => '0 0 * * *'})

      assert_true(errors.any? {|v| v.start_with?('/schedule/every:')}, errors.inspect)
    end

    # 🔴 **4.10.0 リリース前レビュー 赤 C: 頻度 0 の `every` を NG にすること。**
    #
    # ⚠⚠ `parse_duration` は `'0s'` / `'0'` / `'0m'` で例外を投げず 0 を返すだけなので、
    # パースの成否だけを見ると素通りする。`scheduler.every` は
    # `cannot schedule ... with a frequency of 0` で倒れる＝ 2026-09-05 と同じ形の全停止。
    def test_zero_every_is_ng
      ['0s', '0', '0m', '-5m'].each do |value|
        errors = schedule_errors('schedule' => {'every' => value})

        assert_true(errors.any? {|v| v.start_with?('/schedule/every:')}, "#{value}: #{errors.inspect}")
      end
    end

    # 🔴 **赤 A: 判別キーがどのソースクラスにも一致しない定義を NG にすること。**
    #
    # ⚠ スキーマの `source` は `minProperties: 1` しか見ないので、`keyword` のような
    # 未知のキーも通る。以前の `validate` は WARN どまりで、`register_all` だけが倒れた。
    def test_unmatched_source_is_ng
      sources = [
        {'keyword' => 'プリキュア'},
        {'github' => {'timeline' => 'releases'}},
        {'news' => {}},
        {'feeed' => 'https://example.com/feed'},
      ]
      sources.each do |source|
        errors = SourceValidator.validate(
          'source' => source,
          'dest' => {'hooks' => ['https://example.com/x']},
        )

        assert_true(errors.any? {|v| v.start_with?('/source: no source class matched')},
          "#{source}: #{errors.inspect}")
      end
    end

    # 🔴 **赤 B: 止めた定義は unmatched でも検査しない。**`disable` が唯一の逃げ道。
    def test_disabled_unmatched_source_skips_startup_check
      assert_empty(SourceValidator.startup_errors(
        'disable' => true,
        'source' => {'feeed' => 'https://example.com/feed'},
      ))
    end

    # 🔴 **#1600 の Codex P2: 実際に使われるスケジュールで判定すること。**
    #
    # ⚠⚠ `IcalendarSource` は既定 cron（`0 0 * * *`）を持ち、`register` は `every` より
    # cron を優先するので、**`every` に何を書いても起動は倒れない**。生の `every` を見て
    # NG にすると「起動はできるのに reload は拒否される」になる。
    def test_every_ignored_when_default_cron_wins
      ['0s', '5x'].each do |value|
        assert_empty(schedule_errors(
          'source' => {'ical' => 'https://example.com/c.ics'},
          'schedule' => {'every' => value},
        ), value)
      end
    end

    # ⚠ **実体の生成が例外になる定義は、起動の `Source.all` も同じ例外で倒れる。**
    # validate / reload を例外で止めず、指摘として返すこと。
    def test_source_construction_error_is_reported
      errors = SourceValidator.schedule_errors('source' => {'feed' => 42})

      assert_true(errors.any? {|v| v.start_with?('/source:')}, errors.inspect)
    end

    # ⚠ **#1601 の Codex P2: スキーマ違反の `schedule`（Hash でない）で reload を拒否しないこと。**
    # 起動は `/schedule/*` が無いものとして既定の schedule で通る。型違いはスキーマの担当。
    def test_non_hash_schedule_left_to_schema
      keys = ['feed', 'ical']
      ['broken', ['a']].each do |schedule|
        keys.each do |key|
          assert_empty(SourceValidator.schedule_errors(
            'source' => {key => 'https://example.com/x'},
            'schedule' => schedule,
          ), "#{key}: #{schedule.inspect}")
        end
      end
    end

    def test_invalid_at_is_ng
      errors = schedule_errors('schedule' => {'at' => 'not a time'})

      assert_true(errors.any? {|v| v.start_with?('/schedule/at:')}, errors.inspect)
    end

    # 🔴 **止めたソースは検査しない。**`Scheduler#desired_sources` が弾くので起動は
    # 倒れない。**「直せないなら disable すれば通る」が `source reload` の拒否 (#1570)
    # の唯一の逃げ道**なので、ここが厳しいと逃げ道ごと塞ぐ。
    def test_disabled_source_skips_schedule_check
      assert_empty(schedule_errors(
        'disable' => true,
        'schedule' => {'cron' => 'not a cron'},
      ))
    end

    # 🔴 **#1570 の Codex P2: register が実際に使う 1 本だけを見ること。**
    #
    # ⚠ スキーマは複数キーを許す。`register` は `at` > `cron` > `every` の順で
    # **最初の 1 本しか使わない**ので、`at` が妥当なら壊れた `cron` があっても起動する。
    # ⚠⚠ 全部を見ると**「起動はできるのに reload は拒否される」**＝ #1570 が直した
    # 食い違いを、向きだけ変えて自分で作ることになる。
    def test_ignores_schedule_keys_register_never_uses
      assert_empty(schedule_errors(
        'schedule' => {'at' => '2099-12-31 00:00', 'cron' => 'not a cron'},
      ))
    end

    # 逆に、実際に使われるほうが壊れていれば拾う。
    def test_reports_the_key_register_actually_uses
      errors = schedule_errors(
        'schedule' => {'cron' => 'not a cron', 'every' => '5m'},
      )

      assert_true(errors.any? {|v| v.start_with?('/schedule/cron:')}, errors.inspect)
    end

    # 🔴 **#1570 の Codex P1: remind ジョブも起動を倒しうる。**
    #
    # ⚠ `IcalendarSource#register` は `schedule_remind` を**本体より先に**呼ぶ。
    # ⚠⚠ `minutes: 0` は `parse_duration` では通る（0 を返すだけ）が、`every` が
    # `cannot schedule ... with a frequency of 0` で倒れる。
    def test_zero_remind_minutes_is_ng
      errors = schedule_errors(
        'source' => {'ical' => 'https://example.com/c.ics'},
        'schedule' => {'cron' => '0 0 * * *', 'remind' => {'enable' => true, 'minutes' => 0}},
      )

      assert_true(errors.any? {|v| v.start_with?('/schedule/remind/minutes:')}, errors.inspect)
    end

    # ⚠ **4.10.0 リリース前レビュー 黄 0: 文字列の minutes も起動と同じ組み立てで判定すること。**
    #
    # `IcalendarSource#schedule_remind` は `"#{minutes}m"` を組むので、`'0'` は `0m` で倒れ、
    # `'abc'` は `abcm` でパースに失敗する。⚠⚠ `source reload` はスキーマを見ないので、
    # ここで型を理由に見送ると**誰も見ないまま起動だけが倒れる**。一方 `'5'` は `5m` で起動する。
    def test_string_remind_minutes_follows_schedule_remind
      ical = {'source' => {'ical' => 'https://example.com/c.ics'}}
      ['0', 'abc'].each do |minutes|
        errors = SourceValidator.schedule_errors(
          ical.merge('schedule' => {'remind' => {'enable' => true, 'minutes' => minutes}}),
        )

        assert_true(errors.any? {|v| v.start_with?('/schedule/remind/minutes:')}, "#{minutes}: #{errors}")
      end

      assert_empty(SourceValidator.schedule_errors(
        ical.merge('schedule' => {'remind' => {'enable' => true, 'minutes' => '5'}}),
      ))
    end

    # ⚠ **remind ジョブを立てるのは IcalendarSource だけ。**他のソースでは無視される
    # 設定なので、ここで NG にすると「起動はできるのに reload は拒否される」になる。
    def test_remind_ignored_for_sources_that_never_schedule_it
      assert_empty(schedule_errors(
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'every' => '5m', 'remind' => {'enable' => true, 'minutes' => 0}},
      ))
    end

    # 省略時の既定 (5 分) は妥当。⚠ ここが IcalendarSource#remind_minutes とずれると
    # 「省略時は倒れないのに明示すると倒れる」（またはその逆）になる。
    def test_default_remind_minutes_passes
      assert_empty(schedule_errors(
        'source' => {'ical' => 'https://example.com/c.ics'},
        'schedule' => {'cron' => '0 0 * * *', 'remind' => {'enable' => true}},
      ))
    end

    # 📌 **スキーマと「起動が倒れるか」は別の線引き。**`minimum: 1` は authoring の
    # ゲート（`validate` / `add` / `edit`）なので、remind を立てないソースでも NG にする。
    # ⚠ 一方 `schedule_errors`（＝ `reload` の拒否条件）は起動が倒れるものだけ。
    # **validate のほうが厳しい**のは意図どおり。
    def test_schema_rejects_zero_remind_minutes_for_any_source
      assert_false(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'schedule' => {'every' => '5m', 'remind' => {'enable' => true, 'minutes' => 0}},
      ))
    end

    # 🔴 **#1598 の Codex P1: 型違いでも起動が倒れるなら拾うこと。**
    #
    # ⚠⚠ 以前は「型違いはスキーマの担当」として見送っていたが、**`source reload` は
    # スキーマを見ない**。YAML の `every: 0` は数値になり、`scheduler.every(0)` は倒れる。
    # 一方 `every: 300`（数値の秒）や `at` の時刻オブジェクトは起動できるので拾わない。
    def test_non_string_schedule_follows_scheduler
      [{'every' => 0}, {'every' => -5}, {'cron' => 42}, {'every' => 0.1}].each do |schedule|
        errors = schedule_errors('schedule' => schedule)

        assert_true(errors.any? {|v| v.start_with?("/schedule/#{schedule.keys.first}:")},
          "#{schedule}: #{errors}")
      end
      [{'every' => 300}, {'at' => Time.now + 86_400}].each do |schedule|
        assert_empty(schedule_errors('schedule' => schedule), schedule.to_s)
      end
    end

    def test_missing_required
      assert_not_empty(SourceValidator.validate('source' => {'feed' => 'https://example.com/feed'}))
      assert_false(SourceValidator.valid?('dest' => {'hooks' => ['https://example.com/x']}))
    end

    def test_unknown_property
      assert_false(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'lemmy' => {'host' => 'x'}},
      ))
    end

    # 4.0 で消したつもりで残っていた項目 (#1700)
    def test_dest_category_is_removed
      source = {'feed' => 'https://example.com/feed'}
      dest = {'hooks' => ['https://example.com/x']}

      assert_true(SourceValidator.valid?('source' => source, 'dest' => dest))
      assert_false(SourceValidator.valid?(
        'source' => source,
        'dest' => dest.merge('category' => 'news'),
      ))
    end

    def test_incomplete_subobject
      # mastodon は url/token 両方必須
      assert_false(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'mastodon' => {'url' => 'https://example.com'}},
      ))
    end

    def test_wrong_type
      assert_false(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'tags' => 'not-an-array'},
      ))
    end

    def test_enum_violation
      assert_false(SourceValidator.valid?(
        'source' => {'github' => {'repository' => 'a/b', 'timeline' => 'bogus'}},
        'dest' => {'hooks' => ['https://example.com/x']},
      ))
    end

    # #1473: 宛先ゼロは validate を通ってしまい、no-op success を積み続ける
    def test_dest_without_destination
      assert_false(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {},
      ))
      assert_false(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'tags' => ['a']},
      ))
    end

    def test_dest_with_empty_hooks
      assert_false(SourceValidator.valid?(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => []},
      ))
    end

    # 死蔵定義（chinachu 等）は dest: {} のまま置いてあるので免除する
    def test_disabled_source_may_have_no_destination
      assert_true(SourceValidator.valid?(
        'disable' => true,
        'source' => {'github' => {'repos' => 'Chinachu/Chinachu', 'timeline' => 'commits'}},
        'dest' => {},
      ))
    end

    def test_enabled_source_needs_destination_even_if_disable_false
      assert_false(SourceValidator.valid?(
        'disable' => false,
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {},
      ))
    end

    def test_each_destination_kind_satisfies_requirement
      [
        {'hooks' => ['https://example.com/x']},
        {'mastodon' => {'url' => 'https://example.com', 'token' => 't'}},
        {'misskey' => {'url' => 'https://example.com', 'token' => 't'}},
        {'line' => {'user_id' => 'u', 'token' => 't'}},
        {'piefed' => {
          'host' => 'h',
          'user_id' => 'u',
          'password' => 'p',
          'community_id' => 1,
        }},
        {'nostr' => {'private_key' => 'k'}},
      ].each do |dest|
        assert_true(
          SourceValidator.valid?('source' => {'feed' => 'https://example.com/feed'}, 'dest' => dest),
          "#{dest.keys.first} が宛先として認められていない",
        )
      end
    end

    def test_empty_source
      # source は最低 1 プロパティ必須
      assert_false(SourceValidator.valid?(
        'source' => {},
        'dest' => {'hooks' => ['https://example.com/x']},
      ))
    end

    # #1470: silence_tolerance は opt-in なのでスキーマ上は妥当だが、
    # 宣言しなければサイレント不発の検知が丸ごと効かない
    # 🔴 **スキーマ項目そのものを守る（レビュー R2 / M12）。**monitor は
    # additionalProperties: false なので、この項目が消えた瞬間に docs に書いた
    # 設定例が source validate / source edit で弾かれる。⚠ それを検知するテストが無かった。
    def test_valid_monitor_error_streak_threshold
      base = {
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => ['https://example.com/x']},
      }

      assert_true(SourceValidator.valid?(base.merge('monitor' => {'error_streak_threshold' => 4})))
      assert_true(SourceValidator.valid?(base.merge('monitor' => {'error_streak_threshold' => 28})))
      # minimum: 1 / type: integer
      assert_false(SourceValidator.valid?(base.merge('monitor' => {'error_streak_threshold' => 0})))
      assert_false(SourceValidator.valid?(base.merge('monitor' => {'error_streak_threshold' => '4'})))
    end

    # 🔴 #1704: 期間の pattern は文字列全体に当てる（`^…$` だと改行の後ろだけで通っていた）。
    def test_duration_pattern_matches_whole_string
      base = {'source' => {'feed' => 'https://example.com/feed'}, 'dest' => {'hooks' => ['https://example.com/x']}}

      assert_true(SourceValidator.valid?(base.merge('monitor' => {'silence_tolerance' => '30d'})))
      assert_false(SourceValidator.valid?(base.merge('monitor' => {'silence_tolerance' => "0 0 * * *\n30d"})))
    end

    # #1704: 1 つの定義が複数のソースクラスに当たったら WARN（二重に走る）。
    def test_warnings_multiple_match
      base = {'dest' => {'hooks' => ['https://example.com/x']}, 'monitor' => {'silence_tolerance' => '7d'}}
      single = base.merge('source' => {'feed' => 'https://example.com/feed'})
      double = base.merge('source' => {'calendar' => 'https://example.com/a.ics', 'ical' => {'command' => ['bin/x']}})

      assert_empty(SourceValidator.warnings(single))
      warnings = SourceValidator.warnings(double)

      assert_equal(1, warnings.size)
      assert_include(warnings.first, '2 本のソースとして立ちます')
    end

    # #1625: 投稿はリダイレクトを追わない。`http://` の宛先が https へ転送する構成だと
    # 投稿が全部 error になるので、スキーマは通したまま WARN で知らせる。
    def test_warnings_insecure_dest
      digest = 'fa9c541e163ff35ac49e12dd5ad71dc4e27876a3a5514f46d074e9b6f190652d'
      base = {
        'source' => {'feed' => 'https://example.com/feed'},
        'monitor' => {'silence_tolerance' => '7d'},
      }
      secure = base.merge('dest' => {
        'hooks' => ['https://example.com/x', {'url' => 'https://example.com/y'}],
        'mastodon' => {'url' => 'https://mastodon.example', 'token' => 't'},
      })

      assert_empty(SourceValidator.warnings(secure))

      insecure = base.merge('dest' => {
        'hooks' => ["http://hook.example/mulukhiya/webhook/#{digest}", {'url' => 'http://room.example/webhook'}],
        'mastodon' => {'url' => 'http://mastodon.example', 'token' => 't'},
        'misskey' => {'url' => 'HTTP://misskey.example', 'token' => 't'},
      })

      assert_true(SourceValidator.valid?(insecure), 'スキーマ上は妥当なので NG にはしない')
      warnings = SourceValidator.warnings(insecure)

      assert_equal(4, warnings.size)
      assert_match(%r{\A/dest/hooks/0 .*hook\.example}, warnings[0])
      assert_match(%r{\A/dest/hooks/1/url .*room\.example}, warnings[1])
      assert_match(%r{\A/dest/mastodon/url .*mastodon\.example}, warnings[2])
      assert_match(%r{\A/dest/misskey/url .*misskey\.example}, warnings[3])
      assert_not_include(warnings.join, digest, 'webhook の digest を出さない')
    end

    # ⚠ `/schedule/at`（1 回きり）のソースは silence_tolerance の指摘を出さないが、
    # 宛先の指摘は間隔に関係なく出す。無効なソースには何も出さない。
    def test_warnings_insecure_dest_regardless_of_schedule
      once = {
        'source' => {'text' => 'x'},
        'schedule' => {'at' => '2030-01-01 00:00'},
        'dest' => {'hooks' => ['http://hook.example/x']},
      }

      assert_equal(1, SourceValidator.warnings(once).size)
      assert_empty(SourceValidator.warnings(once.merge('disable' => true)))
    end

    # 🔴 Codex P1 (#1558): しきい値に到達するのに retention_days より長くかかる
    # 組み合わせを弾く。⚠ **どれだけ連続で失敗しても 503 にならない**設定になる。
    def test_warnings_unreachable_error_streak_threshold
      retention = Config.instance['/monitor/retention_days']
      daily = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => '1 0 * * *'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d'},
      }

      # 日次 × retention+1 回ぶん = 窓に入らない
      warnings = SourceValidator.warnings(
        daily.merge('monitor' => {'silence_tolerance' => '7d',
                                  'error_streak_threshold' => retention + 1}),
      )

      assert_equal(1, warnings.size)
      assert_match(/error_streak_threshold/, warnings.first)
      assert_match(/retention_days/, warnings.first)

      # 日次 × retention 回ぶんなら収まる
      assert_empty(SourceValidator.warnings(
        daily.merge('monitor' => {'silence_tolerance' => '7d',
                                  'error_streak_threshold' => retention}),
      ))
      # ⚠ 既定（未指定）と 1 は指摘しない
      assert_empty(SourceValidator.warnings(daily))
      assert_empty(SourceValidator.warnings(
        daily.merge('monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 1}),
      ))
    end

    # #1769: WARN は種別ごとの既定値（`/source_defaults`）を足した値で判定する。
    # ⚠ 既定は `config/local.yaml` と同じ形から `key_flatten` で入れる（キーが小文字になる）。
    def test_warnings_with_source_defaults
      retention = Config.instance['/monitor/retention_days']
      daily = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => '1 0 * * *'},
        'dest' => {'hooks' => ['https://example.com/x']},
      }
      defaults = {'source_defaults' => {'FeedSource' => {'monitor' => {
        'silence_tolerance' => '7d', 'error_streak_threshold' => retention + 1
      }}}}.key_flatten
      defaults.each {|path, value| config[path] = value}

      warnings = SourceValidator.warnings(daily)

      # 既定の silence_tolerance が効いているので「未設定」とは言わない
      assert_false(warnings.any? {|v| v.include?('silence_tolerance が未設定')})
      # 既定のしきい値が到達不能なら言う
      assert_true(warnings.any? {|v| v.include?('error_streak_threshold')})
      # 定義で `null` にして既定を外したら「未設定」
      assert_true(SourceValidator.warnings(daily.merge('monitor' => {'silence_tolerance' => nil}))
        .any? {|v| v.include?('silence_tolerance が未設定')})
      # 定義の値が既定に勝つ
      assert_empty(SourceValidator.warnings(daily.merge('monitor' => {'error_streak_threshold' => retention})))
    ensure
      defaults&.each_key {|path| config.delete(path)}
    end

    # 🔴 **#1587 (Codex P2): 不均一な cron は「次の 2 回の間隔」で外挿できない。**
    #
    # `0 0 * * 1-5`（平日のみ）は retention 14 日の窓に **10 回**しか発火しないので、
    # しきい値 12 には到達できない。⚠ 旧実装は**隣り合う 2 回の間隔**（月曜に叩けば
    # 1 日）を全体へ引き伸ばしていたので、12 日 ≦ 14 日 と読んで見逃した。
    #
    # ⚠⚠ **`source validate` を叩いた曜日で結果が変わってはいけない。**月曜と金曜の
    # 両方で固定して、どちらでも同じ結論になることまで見る（旧実装は金曜だと
    # 3 日刻みと読むので警告が出た＝**同じ設定なのに曜日で答えが違った**）。
    def test_warnings_count_actual_cron_occurrences_regardless_of_weekday
      weekday_cron = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => '0 0 * * 1-5'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 12},
      }

      # 2026-09-14 は月曜 / 2026-09-18 は金曜
      ['2026-09-14 12:00:00', '2026-09-18 12:00:00'].each do |at|
        warnings = with_time_frozen(Time.parse(at)) {SourceValidator.warnings(weekday_cron)}

        assert_equal(1, warnings.size, "#{at} で結論が変わっている")
        assert_match(/error_streak_threshold/, warnings.first)
        assert_match(/10 回だけ/, warnings.first, warnings.first)
      end
    end

    # 🔴 **#1594 の Codex P2: 窓の起点を「今」に固定しないこと。**
    #
    # ⚠⚠ `0 0 1,2 * *` は月の半ばに数えると次の 14 日で 0 回だが、**1 日と 2 日の失敗は
    # 同じ retention の窓に入る**のでしきい値 2 には届く。叩いた日で結論を変えない。
    def test_warnings_clustered_cron_is_evaluated_over_any_window
      clustered = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => '0 0 1,2 * *'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 2},
      }
      unreachable = clustered.merge(
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 3},
      )

      ['2026-09-15 12:00:00', '2026-09-01 12:00:00'].each do |at|
        with_time_frozen(Time.parse(at)) do
          assert_empty(SourceValidator.warnings(clustered), at)
          warnings = SourceValidator.warnings(unreachable)

          assert_equal(1, warnings.size, at)
          assert_match(/最大 2 回だけ/, warnings.first)
        end
      end
    end

    # ⚠ **#1602 の Codex P2: 閏年にだけ窓に揃う cron を見落とさないこと。**
    # `0 0 28,29 2 *` は平年だと 2 月 28 日の 1 回だけだが、閏年は 28 日と 29 日が同じ窓に入る。
    # 2026-09 から 1 年だけ並べると 2028 年に届かない。
    def test_warnings_leap_day_cron_is_reachable
      leap = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => '0 0 28,29 2 *'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 2},
      }

      with_time_frozen(Time.parse('2026-09-15 12:00:00')) do
        assert_empty(SourceValidator.warnings(leap))
        warnings = SourceValidator.warnings(
          leap.merge('monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 3}),
        )

        assert_match(/最大 2 回だけ/, warnings.first.to_s)
      end
    end

    # ⚠ **#1602 の Codex P2: 固定間隔は発火を並べずに計算すること。**スキーマはしきい値に
    # 上限を置いていないので、`every: 1s` に巨大な値を置くと数千万件を並べることになる。
    def test_warnings_fixed_interval_is_computed
      retention = Config.instance['/monitor/retention_days']
      warnings = SourceValidator.warnings(
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'every' => '1s'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 10_000_000},
      )

      assert_match(/最大 #{retention * 86_400} 回だけ/, warnings.first.to_s)
    end

    # ⚠ 密で長周期の cron は走査の上限で打ち切り、判定できないので警告しない
    # （WARN は助言なので「出しすぎない」側に倒す）。
    def test_warnings_give_up_on_dense_long_cycle_cron
      assert_empty(SourceValidator.warnings(
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => '* * * 1-11 *'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 1_000_000},
      ))
    end

    # 🔴 **#1594 の Codex P2: 複数のクラスにマッチした定義は、全インスタンスの発火を数える。**
    #
    # `source.calendar` と `source.ical` を両方持つ定義は `IcalendarSource` のジョブが
    # 2 本立ち、どちらも同じソース ID の行を書く＝ 日次でも 14 日で 28 行になる。
    def test_warnings_count_runs_from_every_matched_source
      retention = Config.instance['/monitor/retention_days']
      params = {
        'source' => {'calendar' => 'https://example.com/a.ics', 'ical' => 'https://example.com/b.ics'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => retention * 2},
      }

      assert_equal(2, SourceValidator.send(:matched_sources, params).size, '前提: 2 インスタンス')
      # ⚠ #1704 から、複数のクラスに当たること自体は WARN になる。しきい値の WARN は出ないこと。
      warnings = SourceValidator.warnings(params)

      assert_equal(1, warnings.size)
      assert_include(warnings.first, '2 本のソースとして立ちます')
    end

    # 🔴 **#1587 (Codex P1): `schedule` を省いても実行時には既定で走る。**
    #
    # ⚠⚠ `IcalendarSource#default_cron` は `0 0 * * *`（日次）。旧実装は `schedule` が
    # 無いと検査ごと飛ばしていたので、**retention に収まらないしきい値を素通し**した。
    def test_warnings_use_default_cron_when_schedule_is_omitted
      retention = Config.instance['/monitor/retention_days']
      warnings = SourceValidator.warnings(
        'source' => {'ical' => 'https://example.com/c.ics'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => retention + 1},
      )

      assert_equal(1, warnings.size, '既定 cron (0 0 * * *) が見えていない')
      assert_match(/error_streak_threshold/, warnings.first)
    end

    # ⚠ 一方 `Source#default_period` は `5m` なので、こちらは大きめのしきい値でも収まる。
    # **既定を見るようにしたせいで過剰に警告しない**ことまで押さえる。
    def test_warnings_use_default_period_when_schedule_is_omitted
      assert_empty(SourceValidator.warnings(
        'source' => {'feed' => 'https://example.com/feed'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 100},
      ))
    end

    # 15 分間隔ならしきい値を大きくしても収まる（本番の YouTube 系がこれ）
    def test_warnings_frequent_source_tolerates_large_threshold
      source = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => '0,15,30,45 * * * *'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '90d', 'error_streak_threshold' => 8},
      }

      assert_empty(SourceValidator.warnings(source))
    end

    # ⚠ 壊れた schedule で警告の算出が倒れて validate 全体を止めない
    def test_warnings_survive_broken_schedule
      source = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'cron' => 'not a cron'},
        'dest' => {'hooks' => ['https://example.com/x']},
        'monitor' => {'silence_tolerance' => '7d', 'error_streak_threshold' => 999},
      }

      assert_nothing_raised {SourceValidator.warnings(source)}
      assert_empty(SourceValidator.warnings(source))
    end

    def test_warnings_silence_tolerance_unset
      base = {
        'source' => {'feed' => 'https://example.com/feed'},
        'schedule' => {'every' => '5m'},
        'dest' => {'hooks' => ['https://example.com/x']},
      }

      assert_equal(1, SourceValidator.warnings(base).size)
      assert_empty(SourceValidator.warnings(base.merge('monitor' => {'silence_tolerance' => '7d'})))
      # 無効ソースと、一度きり投稿のソースは監視対象でないので指摘しない
      assert_empty(SourceValidator.warnings(base.merge('disable' => true)))
      assert_empty(SourceValidator.warnings(
        base.merge('schedule' => {'at' => '2026-01-01T00:00:00+09:00'}),
      ))
    end

    private

    # ⚠ **元の `Method` を保存して戻す。**`remove_method` で戻すと本物ごと消える
    # （`Time.now` は singleton class に生えている）＝ `with_sentry_stub` と同じ形。
    def with_time_frozen(time)
      original = Time.method(:now)
      Time.define_singleton_method(:now) {time}
      return yield
    ensure
      Time.define_singleton_method(:now, original)
    end

    # ⚠ **判別キーの無い定義はどのソースにもならず、schedule を検査する対象が無い。**
    # schedule だけを見たいテストでは既定で feed を入れる。
    def schedule_errors(params)
      return SourceValidator.schedule_errors(
        {'source' => {'feed' => 'https://example.com/feed'}}.merge(params),
      )
    end
  end
end
