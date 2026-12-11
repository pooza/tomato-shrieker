module TomatoShrieker
  # 添付（フィードの enclosure ＝ 第三者が書ける URL）を投稿先へ上げる (#1666)。
  #
  # 🔴 **取りにいく先の検証は gem の既定に任せる。**ginseng-fediverse 6.0.0 から
  # `upload_remote_resource` は初段もリダイレクトの各ホップも `Ginseng::PublicHost.validator`
  # を通す（内部ホスト・IP リテラル・解決できない名前は、要求を 1 本も出さずに
  # `GatewayError: Rejected host`）。⚠ ここで自前の検証を足さない＝利用側からは
  # リダイレクト先を検証できず、初段だけの守りが二重に残るだけになる。
  #
  # 🔴 **取れなかった添付は落とし、本文は投稿する。**⚠⚠ 添付の失敗を投稿ごとの失敗に
  # すると、**フィードの書き手が enclosure に 1 本おかしな URL を混ぜるだけで、その
  # エントリが宛先に届かなくなる**（Entry は作成済みなので次の run でも拾われない
  # ＝ #1574）。⚠ 名前解決の一時的な失敗も `Rejected host` で返り、再送されない（ginseng-core 7.1.0 から
  # `GatewayError#rejection` が `:unresolvable_host` になる＝見分けは付くが、扱いは同じ）。
  # ⚠ 投稿先へのアップロードの失敗もここで握る。宛先ごと落ちているなら続く投稿が同じ
  # 理由で落ちるが、**メディアの API だけが通らない形（権限・サイズ上限）は、画像なしの
  # 投稿が成功として続く**＝監視には出ないので、warn `attachment dropped` と Sentry の warning で残す。
  # ⚠ 受信の上限を超えたものも `Ginseng::TooLargeError`（`GatewayError` の子）で同じく落ちる（#1814）。
  # 🔴 **上限は Mastodon の動画の上限（99 MiB）に下げる（#1832・ユーザー決定）。**gem の既定は 256 MiB で、
  # `/http/max_bytes`（10 MiB）の 25 倍。本文は丸ごとメモリに持つので、1 エントリ 4 本 × エントリの並列 ×
  # 添付の並列で、配信元に GB 単位のメモリを持たせうる。Mastodon に上がらない大きさは取っても意味がない。
  # ⚠ Misskey（既定の `maxFileSize` 250 MB）も同じ上限にする＝ Mastodon と揃える。
  module RemoteAttachment
    # Mastodon の `MediaAttachment::VIDEO_LIMIT`（`99.megabytes`）。
    MAX_BYTES = 99 * 1024 * 1024

    def remote_resource_max_bytes
      return MAX_BYTES
    end

    def upload_attachments(attachments, source: nil)
      in_threads = Parallel.processor_count * 2
      ids = Parallel.map(attachments, in_threads:) do |v|
        upload_attachment(v[:image_url], source:)
      end
      return ids.compact
    end

    private

    # ⚠ **ログに出すのはホストまで。**署名付きの画像 URL はクエリに資格情報を持つ。
    # ⚠ 読めない URL は、ginseng-core 7.2.0 からは URL そのものも（`parse_request_uri`）
    # `GatewayError` で上がる（メッセージは伏せてある）。`URI::InvalidURIError` /
    # `Addressable::URI::InvalidURIError` を並べているのは、それより前の版の名残の受け口（#1839）。
    def upload_attachment(url, source: nil)
      return upload_remote_resource(url, {response: :id})
    rescue Ginseng::GatewayError, ::URI::InvalidURIError, Addressable::URI::InvalidURIError => e
      logger.warn(
        source: source&.id,
        shrieker: self.class.to_s,
        message: 'attachment dropped',
        host: attachment_host(url),
        error: dropped_reason(e),
      )
      Package.capture_warning('attachment dropped', source:, shrieker: self.class)
      return nil
    end

    def attachment_host(url)
      return Ginseng::URI.parse(url.to_s)&.host
    rescue Addressable::URI::InvalidURIError
      return nil
    end

    # 🔴 **`InvalidURIError` はクラス名だけを出す（4.15.0 リリース前レビュー）。**メッセージは
    # `bad URI (is not URI?): "<Location 全体>"` で、**読めない URL はログのマスクが素通しに
    # する**ので、リダイレクト先の署名がそのまま残る（実測）。ほかは `Package.error_message`
    # を通す（docs/CLAUDE.md。クラス名が付き、文字コードとマスクも通る）。
    def dropped_reason(error)
      if [::URI::InvalidURIError, Addressable::URI::InvalidURIError].any? {|v| error.is_a?(v)}
        return error.class.to_s
      end
      return Package.error_message(error)
    end
  end
end
