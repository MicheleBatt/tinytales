# Pubblica all'ora stabilita quello che i social non programmano da sé: i post su Instagram e le storie (su Facebook e
# su Instagram). Gira dentro il server dell'app, in un thread che ogni minuto chiama tick!: funziona solo quando l'app
# è accesa (config/initializers/social_scheduler.rb).
#
# Niente pubblicazioni in ritardo (scelta di Michele del 10/12/2026): un programmato si pubblica se l'ora è arrivata
# da al massimo GRACE (il giro è ogni minuto, e un errore passeggero si riprova al giro dopo). Oltre, vuol dire che
# all'ora stabilita l'app era spenta: le pubblicazioni restano segnate come mancate (PostSync#mark_missed!) e
# decide la persona.
#
# Ogni SHORT_STATS_EVERY rilegge anche le statistiche delle storie ancora visibili: Instagram le dà solo per 24 ore,
# e chi non apre l'app in quelle ore le perderebbe.
#
# A ogni giro chiude i piani editoriali finiti e fa partire le revisioni settimanali arrivate al loro giorno e i bilanci
# finali dei piani appena chiusi (PlanReviews).
#
# Se per sbaglio girano due server sullo stesso database, un lock di PostgreSQL fa lavorare un giro alla volta:
# niente doppie pubblicazioni. Non solleva mai errori: i problemi finiscono nel log.
class SocialScheduler
  INTERVAL = 60
  GRACE = 5.minutes
  SHORT_STATS_EVERY = 30.minutes
  LOCK_KEY = 74_500_001

  def self.enabled? = defined?(Rails::Server) && !Rails.env.test? && ENV["SOCIAL_SCHEDULER"] != "0"

  def self.start
    Thread.new do
      Thread.current.name = "social-scheduler"
      loop do
        Rails.application.reloader.wrap { tick! }
        sleep INTERVAL
      end
    end
  end

  # Un giro: pubblica quello che è arrivato all'ora, segna quello che l'ha mancata, promuove i programmati usciti.
  def self.tick!(now: Time.current)
    with_lock do
      due = Publication.joins(:post).merge(Post.scheduled).where(remote_id: nil, missed_at: nil)
                       .where(posts: { publish_at: ..now }).includes(:social_page, post: { media_attachments: :blob }).to_a
      due.group_by(&:post).each do |post, list|
        list = list.reject { |publication| SocialPublishers.native_schedule?(publication.social_page, post) }
        next if list.empty?

        sync = PostSync.new(post, now:)
        if post.publish_at >= now - GRACE
          log(:info, "pubblico «#{post.title}» (#{post.id}) su #{list.map { |p| p.social_page.platform_label }.join(', ')}")
          sync.publish_due!(list)
          list.each(&:reload).select(&:sync_error).each { |p| log(:warn, "«#{post.title}» su #{p.social_page.platform_label}: #{p.sync_error}") }
        else
          log(:warn, "«#{post.title}» (#{post.id}) non è uscito alle #{I18n.l(post.publish_at, format: :short)}: lo segno come mancato")
          sync.mark_missed!(list)
        end
      rescue StandardError => error
        log(:error, "«#{post.title}» (#{post.id}): #{error.class}: #{error.message}")
      end
      Post.promote_due_scheduled!(now)
      refresh_story_stats(now)
      PlanReviews.start_due!(now.to_date, now)
    end
  rescue StandardError => error
    log(:error, "giro non riuscito: #{error.class}: #{error.message}")
  end

  def self.refresh_story_stats(now)
    return if @stories_read_at && @stories_read_at > now - SHORT_STATS_EVERY

    @stories_read_at = now
    live = PostMetrics.readable.merge(Post.stories).where(posts: { publish_at: (now - Post::STORY_LIFETIME).. })
                      .includes(:social_page, :post).to_a
    PostMetrics.refresh(live, now:) if live.any?
  end

  def self.with_lock
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      next unless connection.select_value("SELECT pg_try_advisory_lock(#{LOCK_KEY})")

      begin
        yield
      ensure
        connection.select_value("SELECT pg_advisory_unlock(#{LOCK_KEY})")
      end
    end
  end

  def self.log(level, message) = Rails.logger.public_send(level, "[programmazione] #{message}")
end
