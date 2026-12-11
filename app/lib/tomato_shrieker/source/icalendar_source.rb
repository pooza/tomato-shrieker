require 'icalendar-rrule'

module TomatoShrieker
  class IcalendarSource < Source
    using Icalendar::Scannable
    include CommandRunner
    include GoogleCalendarFixable
    include KeywordFilterable

    def initialize(params)
      super
      @http = HTTP.new
    end

    def default_cron
      return '0 0 * * *'
    end

    def default_period
      return nil
    end

    # コマンドの `command` / `dir` / `env` は `/source/ical` の下に置く (#1691)。
    # ⚠ `/source/command` は `CommandSource` の判別キーなので、同じ名前を使うと
    # 1 つの定義から 2 つのソースが立つ。
    def command_root
      return '/source/ical'
    end

    def ical
      return command_ical if command?
      return Icalendar::Calendar.parse(@http.get_configured(uri)).first
    end

    # コマンドの標準出力を iCalendar として読む (#1691)。
    #
    # ⚠ **空の出力は「該当なし」で正常。**予定 0 件の `VCALENDAR` と同じに扱う。
    # 🔴 **空でないのに読めない出力は例外にする。**パーサは入力によっては例外を出さず
    # 何も返さないだけなので、そのままだと壊れたコマンドが「予定なし」の success を
    # 積み続ける。⚠ ここまでは取得段（`exec` が `entries.to_a` を先に評価している）。
    # ⚠ **パーサの例外をそのまま上げない。**メッセージに出力の値がそのまま入るので、
    # 資格情報を伏せられない（例外メッセージは run_log・`/status.json`・Sentry へ流れる）。
    # 🔴 **例外の型で絞らない（4.16.0 リリース前レビュー）。**`ParseError` が上がるのは strict
    # モードだけで、実際に上がるのは `Icalendar::Values::Date::FormatError`（`ArgumentError`
    # の子・`Failed to parse "<値>"`）など。`ParseError` だけ受けていたときは素通しだった。
    #
    # 🔴 **終わりの `END:VCALENDAR` が無ければ例外にする（#1781）。**exit 0 のまま出力が途中で切れると、
    # パーサは読めたところまでの予定を返す（途中の VEVENT は題が nil のまま入る）＝欠けた予定が
    # success として流れ、残りは黙って消える。⚠ URL の取得は Net::HTTP が長さの食い違いを例外にするので、
    # ここではコマンドの出力だけを見る。
    def command_ical
      output = run_command
      return Icalendar::Calendar.new if output.blank?
      begin
        ical = Icalendar::Calendar.parse(output).first if output.match?(/^END:VCALENDAR\s*\z/i)
      rescue StandardError
        ical = nil
      end
      # ⚠ 伏せてから切り詰める。先に切ると、途中で切れた資格情報が伏せ字に一致しなくなる。
      return ical if ical
      raise "invalid iCalendar output: #{command.masked(output.strip).ellipsize(100)}"
    end

    def exec
      return if disable?
      in_threads = Parallel.processor_count * 2
      # 🔴 **`entries` を取り出してから段を立てる (#1586)。**⚠ ical の取得に失敗した
      # run は取得段。⚠⚠ 予定は時刻で 1 度しか流れないので、エントリ処理段で落ちた
      # ぶんは**取り返せない**。
      #
      # 🔴🔴 **`to_a` で先に評価する (#1615 の Codex P1)。**⚠⚠ `entries` は
      # `enum_for` ＝ **Enumerator なので、代入しただけでは ical を取りに行かない**。
      # しかも Enumerator は `empty?` を持たないので `present?` が**中身を見ずに true**
      # を返す。そのままだと**段を立てた後に `ical` の HTTP / パースが落ちる**ことに
      # なり、取得段の失敗が `entry_stage: true` で保存される。
      targets = entries.to_a
      @delivery_stats&.enter_entry_stage! if targets.present?
      templates # ⚠ `Parallel.each` の前に暖める (#1489・`FeedSource#fetch` と同じ)
      Parallel.each(targets, in_threads:) do |entry|
        template = create_template
        template[:entry] = entry
        template[:remind] = false
        shriek(template:, visibility:)
      end
    end

    def remind
      return if disable?
      return unless remind?
      in_threads = Parallel.processor_count * 2
      # ⚠ リマインドは `exec_with_run_log` を通らない別のジョブなので、ここで宛先を作り直す
      prepare_delivery
      Parallel.each(entries.select {|v| remind_entry?(v)}, in_threads:) do |entry|
        template = create_template
        template[:entry] = entry
        template[:remind] = true
        shriek(template:, visibility:, stats: nil)
      end
      @remind_failing = false
    rescue => e
      # 🔴 **Sentry にも出す（#1781）。**ログだけだと、リマインドが毎回落ちていても誰も気づけない。
      # ⚠ run_log には書かない（本体の run の判定（error_streak・沈黙）にリマインドを混ぜない）。
      # ⚠ **続けて落ちている間は最初の 1 回だけ送る（4.22.0 リリース前レビュー）。**既定では 5 分ごとに
      # 走るので、取得元が 1 時間落ちると 1 ソースで 12 件になる。ログには毎回残す。成功したら解く。
      # ⚠ **本体の run と別のイシューにする（#1832）。**同じ取得元の失敗は同じ題（`Bad response 502` など）に
      # なり、`job` タグでしか見分けられなかった。
      logger.error(source: id, job: 'remind', error: e)
      options = {tags: {source: id, job: 'remind'}, fingerprint: ['{{ default }}', 'remind']}
      Sentry.capture_exception(e, **options) if Sentry.initialized? && !@remind_failing
      @remind_failing = true
    end

    def summary
      return {id:, entries: entries.reject {|v| ignore_entry?(v)}.to_a}
    end

    def days
      return self['/source/days'] || 3
    end

    def entries(&block)
      return enum_for(__method__) unless block
      ical.events
        .map {|event| create_entry(event)}
        .sort_by {|entry| entry[:start_date]}
        .reject {|entry| ignore_entry?(entry)}
        .each(&block)
    end

    def ignore_entry?(entry)
      return true if keyword && !hot_entry?(entry)
      return true if negative_keyword && negative_entry?(entry)
      return true unless shriekable?(entry[:start_date], entry[:end_date])
      return false
    end

    def remind_entry?(entry)
      return false if entry[:all_day]
      time_start = Time.now
      time_end = time_start + remind_every.minutes
      return (time_start..time_end).cover?(entry[:start_date])
    end

    def hot_entry?(entry)
      return entry[:title].match?(keyword) || entry[:body].match?(keyword)
    end

    def negative_entry?(entry)
      return entry[:title].match?(negative_keyword) || entry[:body].match?(negative_keyword)
    end

    def create_entry(event)
      # ⚠ **`DTEND` は `scan_rrule` より先に補う (#1693)。**icalendar-rrule は `DTEND` が無いと
      # `DTSTART` の `to_i` で終了を作るが、終日（`Icalendar::Values::Date`）は `to_i` を持たず落ちる。
      event.dtend ||= event.dtstart
      event = scan_rrule(event) if event.rrule.present?
      start_date = event_time(event.dtstart, 'DTSTART')
      end_date = event_time(event.dtend, 'DTEND')
      data = {
        start_date:,
        end_date:,
        is_today: today?(start_date, end_date),
        countdown: countdown(start_date),
        title: fedi_sanitize(event.summary),
        body: fedi_sanitize(event.description),
        location: fedi_sanitize(event.location),
        all_day: all_day?(event.dtstart) && all_day?(event.dtend),
      }
      data = fix_google_calendar_entry(data) if google?
      return data
    end

    def templates
      @templates ||= {
        default: Template.new(self['/dest/template'] || 'calendar'),
      }
      return @templates
    end

    def uri
      uri = Ginseng::URI.parse(self['/source/calendar'])
      uri ||= Ginseng::URI.parse(self['/source/ical'])
      return nil unless uri&.absolute?
      uri.query_values = {t: Time.now.to_f.to_s}
      return uri.normalize
    end

    def register
      return if disable?
      prepare_command if command?
      schedule_remind if remind?
      return super
    end

    def remind?
      return self['/schedule/remind/enable'] == true
    end

    def remind_minutes
      return nil unless remind?
      return self['/schedule/remind/minutes'] || 5
    end

    alias remind_every remind_minutes

    def self.all(&block)
      return enum_for(__method__) unless block
      Source.all.grep(self).each(&block)
    end

    private

    # ⚠ **値を例外メッセージに入れない（#1781）。**`Time.parse` は `no time information in "…"` と
    # 値を載せ、例外は run_log・`/status.json`・Sentry へ流れる。DTSTART の無い VEVENT もここで落ちる。
    # ⚠ `rescue` の外で投げる（中で投げると元の例外が `cause` に付き、Sentry へ値ごと届く）。
    def event_time(value, name)
      time = Time.parse(value.to_s) rescue nil
      raise ArgumentError, "VEVENT has no readable #{name}" unless time
      return time.getlocal
    end

    def start_time_today
      return Time.parse(Time.now.strftime('%Y/%m/%d 00:00:00'))
    end

    def today?(start_date, end_date)
      start_date = Time.parse(start_date.strftime('%Y/%m/%d 00:00:00'))
      end_date = Time.parse(end_date.strftime('%Y/%m/%d 23:59:59'))
      return (start_date..end_date).cover?(start_time_today)
    end

    def countdown(start_date)
      start_date = Time.parse(start_date.strftime('%Y/%m/%d 00:00:00')).to_date
      return Date.today.upto(start_date).count - 1
    end

    def all_day?(date)
      return true if date.is_a?(Icalendar::Values::Date)
      return true if date.to_s.include?('00:00:00')
      return false
    end

    def shriekable?(start_date, end_date)
      start_date = Time.parse((start_date - days.days).strftime('%Y/%m/%d 00:00:00'))
      end_date = Time.parse(end_date.strftime('%Y/%m/%d 23:59:59'))
      return (start_date..end_date).cover?(start_time_today)
    end

    def scan_rrule(event)
      calendar = Icalendar::Calendar.new
      calendar.event do |e|
        e.dtstart = event.dtstart
        e.dtend = event.dtend
        e.summary = event.summary
        e.description = event.description
        e.location = event.location
        e.rrule = event.rrule.first
      end
      if e = calendar.scan(Date.today, Date.today + days.days).first
        event.dtstart = e.start_time
        event.dtend = e.end_time
      end
      return event
    end

    def schedule_remind
      every = "#{remind_every}m"
      job = Scheduler.instance.scheduler.every(every, {tag: id, overlap: false}) do
        logger.info(source: id, class: self.class.to_s, action: 'remind start')
        remind
        logger.info(source: id, class: self.class.to_s, action: 'remind end')
      rescue => e
        logger.error(source: id, error: e)
      end
      logger.info(source: id, job:, class: self.class.to_s, remind: true, every:)
      return job
    end
  end
end
