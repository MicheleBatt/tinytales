# La sincronizzazione dai social verso l'app: i post pubblicati o programmati direttamente sulle pagine social, senza
# passare da TinyTales, arrivano anche nell'app. Gira insieme all'aggiornamento delle statistiche: aprendo l'elenco
# dei post (lo chiede il browser dopo il caricamento) e prima del report in PDF.
#
# Per ogni pagina social collegata, al massimo una volta ogni FRESH_FOR, si leggono i post dal giorno indicato
# nell'organizzazione (social_sync_since) e si confrontano con quelli dell'app:
# - un post del social che l'app non conosce si crea come post importato (origin «facebook»): testo, data, foto
#   e video vengono dal social; il titolo è la prima riga del testo; nessun autore TinyTales (origin «facebook» o
#   «instagram»);
# - un post importato già presente si aggiorna (testo, data, stato, file se cambiati); titolo e note restano dell'app;
# - un post nato nell'app si aggiorna nel testo, se è stato modificato direttamente sul social (non da Instagram,
#   dove il testo non si modifica: syncs_app_text? del lettore);
# - un post pubblicato che non c'è più sul social: se era importato si elimina; se era nato nell'app torna bozza,
#   con la data in cui è sparito (niente si perde: note, chat e statistiche restano); se però è ancora su un altro
#   social, resta pubblicato e perde solo il collegamento con quella pagina. Solo se la lettura è stata
#   completa, e solo per i post pubblicati dentro il periodo letto (i programmati dall'app non si toccano).
# Gli aggiornamenti automatici del social (immagine del profilo o di copertina) non si importano.
# Rispetta il freno sui limiti di chiamate (PostMetrics.brake) e non solleva mai errori: chi lo usa va avanti.
module SocialImport
  FRESH_FOR = 10.minutes
  READERS = { "facebook" => "SocialImport::Facebook", "instagram" => "SocialImport::Instagram" }.freeze
  Summary = Data.define(:created, :updated, :removed, :reverted) do
    def self.zero = new(created: 0, updated: 0, removed: 0, reverted: 0)
    def +(other) = self.class.new(**to_h.merge(other.to_h) { |_, a, b| a + b })
    def changed? = to_h.values.sum.positive?
  end

  def self.refresh(organization, now: Time.current)
    organization.social_pages.select { |page| page.connected? && READERS.key?(page.platform) }.sum(Summary.zero) do |page|
      next Summary.zero if page.metrics_paused?(now) || (page.posts_synced_at && page.posts_synced_at > now - FRESH_FOR)

      PageSync.new(page, organization, now:).sync!
    end
  end

  class PageSync
    def initialize(page, organization, now:)
      @page = page
      @organization = organization
      @now = now
      @summary = Summary.zero.to_h
    end

    def sync!
      @reader = READERS.fetch(@page.platform).constantize.new(@page)
      since = (@organization.social_sync_since || @organization.created_at.to_date).in_time_zone.beginning_of_day
      result = @reader.read(since:)
      @page.update_column(:posts_synced_at, @now)
      PostMetrics.brake(@page, result, now: @now)
      result.errors.each { |error| log(:warn, error) }

      # Le storie non stanno nel feed della pagina: non vanno confrontate con i post letti, altrimenti sembrerebbero
      # eliminate da Facebook (e scadono comunque da sole dopo 24 ore).
      publications = @page.publications.includes(:post).joins(:post).merge(Post.feed_posts).where.not(remote_id: nil).to_a
      by_remote = publications.each_with_object({}) { |p, map| [ p.remote_id, p.remote_post_id ].compact.each { |id| map[id] = p } }
      seen = Set.new
      result.posts.each do |remote|
        next if remote.automatic

        publication = remote.ids.filter_map { |id| by_remote[id] }.first
        seen << publication.id if publication
        publication ? update(publication, remote) : create(remote)
      rescue StandardError => error
        log(:error, "post #{remote.id}: #{error.class}: #{error.message}")
      end
      if result.complete
        remove_missing(publications.reject { |p| seen.include?(p.id) }, since, total: result.posts.count { |r| !r.scheduled })
      end
      Summary.new(**@summary)
    rescue StandardError => error
      log(:error, "sincronizzazione non riuscita: #{error.class}: #{error.message}")
      Summary.new(**@summary)
    end

    private

    def create(remote)
      post = @organization.posts.new(origin: @page.platform, user: nil, title: title_for(remote), body: remote.message.to_s,
                                     publish_at: remote.time, status: remote.scheduled ? :scheduled : :published)
      post.media = download(remote)
      post.publications.build(social_page: @page, remote_id: remote.id, remote_post_id: remote.id,
                              remote_kind: remote.media.first&.video? ? "video" : "feed",
                              remote_media_ids: remote.media_ids, remote_permalink: remote.permalink, synced_at: @now)
      post.save!(validate: false) # la data di un programmato importato è quella del social, anche se fra pochi minuti
      @summary[:created] += 1
    end

    def update(publication, remote)
      post = publication.post
      changes = {}
      if (post.imported? || @reader.syncs_app_text?) && same_text(remote.message) != same_text(post.body)
        changes[:body] = remote.message.to_s
      end
      if post.imported?
        changes[:publish_at] = remote.time if post.publish_at != remote.time
        status = remote.scheduled ? "scheduled" : "published"
        changes[:status] = status if post.status != status
      end
      changes[:removed_from_social_at] = nil if post.removed_from_social_at
      media_changed = post.imported? && publication.remote_media_ids != remote.media_ids
      return if changes.empty? && !media_changed

      post.assign_attributes(changes)
      post.media = download(remote) if media_changed
      post.save!(validate: false)
      publication.update!(remote_media_ids: remote.media_ids, synced_at: @now) if media_changed
      @summary[:updated] += 1
    end

    # I post pubblicati nel periodo letto che sul social non ci sono più. I programmati dall'app non si toccano
    # (alcuni, come i video, Facebook non li elenca fra i programmati).
    def remove_missing(publications, since, total:)
      missing = publications.select do |publication|
        post = publication.post
        (post.published? || (post.scheduled? && post.imported?)) && post.publish_at.present? && post.publish_at >= since
      end
      return if missing.empty? || suspicious?(missing.size, total)

      missing.each do |publication|
        post = publication.post
        if post.imported?
          post.destroy!
          @summary[:removed] += 1
        elsif post.publications.where.not(id: publication.id).where.not(remote_id: nil).exists?
          publication.clear_remote! # ancora su un altro social: resta pubblicato
          @summary[:reverted] += 1
        else
          publication.clear_remote!
          post.update_columns(status: "draft", removed_from_social_at: @now, updated_at: @now)
          @summary[:reverted] += 1
        end
      end
    end

    # Il testo per il confronto: gli a capo del browser (\r\n) e di Facebook (\n) sono diversi ma il testo è lo stesso.
    def same_text(text) = text.to_s.gsub("\r\n", "\n").strip

    # Il freno di sicurezza: se il social risponde senza post pubblicati, o in un colpo solo sparirebbero più di
    # MAX_REMOVALS post e più della metà di quelli del periodo, è più probabile un problema del social che una
    # cancellazione vera: non si tocca niente, lo si scrive nel log e si riprova alla prossima sincronizzazione.
    MAX_REMOVALS = 3

    def suspicious?(missing, total)
      return false unless total.zero? || (missing > MAX_REMOVALS && missing > (missing + total) / 2)

      log(:warn, "#{missing} post risulterebbero spariti (#{total} letti): troppi per essere vero, non tocco niente")
      true
    end

    # Le foto e i video del post, scaricati dal social (solo dai suoi server, con i controlli di FacebookMedia).
    def download(remote)
      return [] if remote.media.empty?

      media = FacebookMedia.new(@page, client: @reader.client)
      Dir.mktmpdir("importa-", Rails.root.join("tmp")) do |dir|
        remote.media.each_with_index.filter_map do |item, index|
          url = item.video? ? @reader.video_source(item.id) : item.url
          next unless url

          path = Pathname(media.fetch!(url, File.join(dir, "#{format('%02d', index + 1)}-#{item.id}"), video: item.video?))
          { io: StringIO.new(path.binread), filename: "facebook-#{item.id}#{path.extname}", content_type: Marcel::MimeType.for(path) }
        rescue FacebookMedia::Error => error
          log(:warn, "file #{item.id}: #{error.message}")
          nil
        end
      end
    end

    # La prima riga del testo, senza emoji né spazi superflui; senza testo, la data.
    def title_for(remote)
      line = remote.message.lines.map(&:strip).find(&:present?).to_s
      line = line.gsub(/[\p{Extended_Pictographic}\u{FE0F}\u{200D}]/, "").squish
      line.presence&.truncate(90, separator: " ") || "Post del #{I18n.l(remote.time.to_date, format: '%-d %B %Y')}"
    end

    def log(level, message) = Rails.logger.public_send(level, "[sincronizzazione #{@page.platform_label}] #{message}")
  end
end
