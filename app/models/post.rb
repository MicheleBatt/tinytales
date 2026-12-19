# Un post o una storia da pubblicare su una o più pagine social della sua organizzazione.
# Post e storie stanno nella stessa tabella e si gestiscono allo stesso modo (chat con Claude, statistiche, calendario);
# kind dice che cosa è il record, si sceglie alla creazione e non cambia più. Una storia non ha testo: solo immagini
# e video, che sul social escono uno dopo l'altro nella stessa storia, nell'ordine degli allegati.
class Post < ApplicationRecord
  KINDS = { "post" => "Post", "story" => "Storia" }.freeze
  # Una storia resta visibile sul social per 24 ore, poi scade da sola.
  STORY_LIFETIME = 24.hours
  # Su Facebook e su Instagram un video di una storia dura al massimo 60 secondi.
  STORY_VIDEO_MAX = 60

  enum :status, { draft: "draft", scheduled: "scheduled", published: "published" },
       default: :draft, validate: true

  belongs_to :organization
  # Chi l'ha creato nell'app (anche se l'ha preparato Claude): obbligatorio, e non si cambia dal form.
  # Un post pubblicato direttamente su un social e importato (origin «facebook» o «instagram») non ha un autore TinyTales.
  belongs_to :user, optional: true

  # Da dove viene il post: creato nell'app, o pubblicato direttamente su Facebook o su Instagram e importato (SocialImport).
  ORIGINS = %w[tinytales facebook instagram].freeze
  validates :origin, inclusion: { in: ORIGINS }
  validates :user, presence: true, unless: :imported?
  has_many :publications, dependent: :destroy
  has_many :social_pages, through: :publications
  has_one :assistant_conversation, dependent: :destroy
  # La casella del piano editoriale che questo post realizza, se c'è.
  has_one :plan_slot, class_name: "EditorialPlanSlot", dependent: :nullify

  # Immagini e video, nell'ordine in cui vanno caricati sul social.
  has_many_attached :media do |attachable|
    attachable.variant :thumb, resize_to_fill: [ 640, 480, { gravity: "North" } ], preprocessed: false
  end

  class TransitionError < StandardError; end

  # Pubblicato direttamente sul social e importato: testo, data e file arrivano dal social e qui sono in sola lettura
  # (i social non lasciano a un'app modificare i post che non ha creato); titolo e note restano dell'app.
  def imported? = origin != "tinytales"

  def origin_label = { "facebook" => "Facebook", "instagram" => "Instagram" }.fetch(origin, "TinyTales")

  attribute :kind, :string, default: "post"
  validates :kind, inclusion: { in: KINDS.keys }
  validate :kind_unchanged, on: :update

  def story? = kind == "story"
  def kind_label = KINDS.fetch(kind, kind.to_s)

  scope :stories, -> { where(kind: "story") }
  scope :feed_posts, -> { where(kind: "post") }

  # Una storia pubblicata da più di 24 ore: sul social non si vede più.
  def story_expired?(now = Time.current) = story? && published? && publish_at.present? && publish_at <= now - STORY_LIFETIME

  # Una storia non ha testo da pubblicare: se ne arriva uno (da un form o da un archivio), si scarta.
  before_validation { self.body = "" if story? }

  validates :title, presence: true
  # La data può mancare solo nelle bozze: chi è programmato o pubblicato ce l'ha sempre.
  validates :publish_at, presence: true, unless: :draft?
  validate :media_are_images_or_videos
  validate :scheduled_time_in_future, if: -> { scheduled? && publish_at_changed? && publish_at.present? }

  # Va dichiarato dopo has_many_attached: così parte quando gli allegati sono già salvati.
  after_save :store_media_order, if: -> { @media_assigned_order }

  # Senza un ordinamento scelto nei filtri: dal più lontano nel futuro al più vecchio.
  # In PostgreSQL i post senza data vengono per primi, come bozze ancora da collocare.
  scope :newest_first, -> { order(publish_at: :desc, id: :desc) }

  # Ordinamento per statistiche («Ordine» nei filtri: s=views desc, s=reach asc, s=reactions desc…). Ransack, se l'ordinamento non è
  # una colonna, usa lo scope sort_by_<nome>_<verso>. Conta il totale all'ultima lettura, sommato sui social, come nelle
  # pagine; i post non pubblicati o senza letture vanno in fondo in entrambi i versi.
  STATS_TOTALS_JOIN = <<~SQL.squish
    LEFT JOIN (
      SELECT publications.post_id, SUM(latest.total_views) AS views, SUM(latest.total_reach) AS reach,
             SUM(latest.total_reactions) AS reactions, SUM(latest.total_shares) AS shares
      FROM (SELECT DISTINCT ON (publication_id) publication_id, total_views, total_reach, total_reactions, total_shares
            FROM publication_metrics ORDER BY publication_id, measured_on DESC) latest
      JOIN publications ON publications.id = latest.publication_id
      GROUP BY publications.post_id
    ) post_totals ON post_totals.post_id = posts.id AND posts.status = 'published'
  SQL

  %w[views reach reactions shares].each do |field|
    %w[asc desc].each do |dir|
      scope :"sort_by_#{field}_#{dir}", lambda {
        joins(STATS_TOTALS_JOIN).select("posts.*", "post_totals.#{field} AS stats_#{field}")
                                .order(Arel.sql("stats_#{field} #{dir.upcase} NULLS LAST, posts.publish_at DESC NULLS LAST, posts.id DESC"))
      }
    end
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[title body notes status kind publish_at created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[social_pages]
  end

  # Filtri dell'elenco che non sono colonne: da dove viene il post e se ha immagini o video (q[origin_kind], q[with_media]).
  def self.ransackable_scopes(_auth_object = nil) = %i[origin_kind with_media]

  # «app»: creati in TinyTales; «social»: pubblicati direttamente su una pagina social e importati.
  scope :origin_kind, lambda { |kind|
    case kind.to_s
    when "app" then where(origin: "tinytales")
    when "social" then where.not(origin: "tinytales")
    else all
    end
  }

  # «any»: almeno un'immagine o un video; «image»: almeno un'immagine; «video»: almeno un video; «none»: nessuno dei due.
  MEDIA_FILTERS = { "any" => %w[image/% video/%], "image" => %w[image/%], "video" => %w[video/%] }.freeze
  scope :with_media, lambda { |kind|
    kind = kind.to_s
    if kind == "none" then where.not(id: with_attachments_of(MEDIA_FILTERS["any"]))
    elsif MEDIA_FILTERS.key?(kind) then where(id: with_attachments_of(MEDIA_FILTERS[kind]))
    else all
    end
  }

  # Gli id dei post con almeno un allegato di uno di questi tipi (content_type con LIKE, per esempio «image/%»).
  def self.with_attachments_of(patterns)
    ActiveStorage::Attachment.joins(:blob).where(record_type: "Post", name: "media")
                             .where(patterns.map { "active_storage_blobs.content_type LIKE ?" }.join(" OR "), *patterns)
                             .select(:record_id)
  end

  # Il form assegna i file nell'ordine voluto: prima gli id firmati di quelli da tenere,
  # poi i nuovi caricamenti. Ci annotiamo quell'ordine per salvarlo dopo il salvataggio.
  def media=(attachables)
    @media_assigned_order = Array(attachables).compact_blank
    super
  end

  # Gli allegati nell'ordine salvato; quelli non ancora ordinati vanno in fondo, per data di caricamento.
  def ordered_media
    positions = media_order.each_with_index.to_h
    media.sort_by { |file| [ positions.fetch(file.blob_id, positions.size), file.id || 0 ] }
  end

  def images = ordered_media.select(&:image?)
  def videos = ordered_media.select(&:video?)
  def cover = images.first || ordered_media.first

  # Un post con la data passata che non risulta pubblicato va controllato.
  def overdue?(now = Time.current)
    publish_at.present? && publish_at < now && !published?
  end

  # Ogni post nasce bozza. Una bozza si può sempre:
  # - pubblicare subito, qualunque data abbia: la data diventa quella vera di uscita;
  # - programmare, a una data futura (scelta nella finestra di Programma, o quella già impostata).
  # Un post pubblicato si può sempre spubblicare: torna bozza.
  # Un post importato si pubblica, programma e modifica solo dal social da cui viene.
  # Post e storie si programmano allo stesso modo. Quello che il social non programma da sé (Instagram, le storie)
  # lo pubblica l'app all'ora stabilita (SocialScheduler), se in quel momento è accesa.
  def publishable?(_now = Time.current) = draft? && !imported?
  def schedulable?(now = Time.current) = draft? && !imported? && publish_at.present? && publish_at > now
  # Si può spostare a un altro giorno dal calendario: una bozza (anche senza data), o un programmato non ancora uscito.
  def movable?(now = Time.current) = !imported? && (draft? || (scheduled? && publish_at > now))
  # L'ora di una bozza senza data quando dal calendario riceve un giorno.
  DEFAULT_TIME = { hour: 18, min: 30 }.freeze
  # La stessa ora in un altro giorno (l'ora italiana, anche a cavallo del cambio dell'ora legale); senza data, DEFAULT_TIME.
  def publish_at_on(day)
    return day.in_time_zone.change(DEFAULT_TIME) unless publish_at

    publish_at.in_time_zone.change(year: day.year, month: day.month, day: day.day)
  end
  # Una bozza con la data passata: per programmarla bisogna sceglierne una nuova.
  def date_expired?(now = Time.current) = draft? && publish_at.present? && publish_at <= now

  def publish!(now = Time.current)
    raise TransitionError, "Si può pubblicare solo una bozza." unless publishable?(now)

    update!(status: :published, publish_at: now, removed_from_social_at: nil)
  end

  # All'ora stabilita un programmato diventa pubblicato, quando non c'è più niente da pubblicare: Facebook pubblica
  # da sé i suoi post, e le pubblicazioni che toccano all'app (SocialScheduler) sono uscite o sono segnate come mancate.
  def self.promote_due_scheduled!(now = Time.current)
    waiting = Publication.where(remote_id: nil, missed_at: nil).select(:post_id)
    scheduled.where(publish_at: ..now).where.not(id: waiting).update_all(status: "published", updated_at: now)
  end

  # Le pubblicazioni che all'ora stabilita non sono uscite perché l'app era spenta (SocialScheduler).
  def missed_publications = publications.select(&:missed?)

  def schedule!(now = Time.current)
    raise TransitionError, "Per programmare una bozza serve una data di pubblicazione nel futuro." unless schedulable?(now)

    update!(status: :scheduled, removed_from_social_at: nil)
  end

  # Pubblicato o programmato: torna bozza. Un programmato tiene la sua data, da riproporre con «Programma».
  def unpublish!
    raise TransitionError, "Si può spubblicare solo un post pubblicato o programmato." unless published? || scheduled?

    update!(status: :draft)
  end

  private

  # L'ordine è quello in cui i file sono stati assegnati: file già salvati (id firmati) e caricamenti nuovi,
  # mescolati come li ha messi la persona. Active Storage tiene i blob nello stesso ordine.
  def store_media_order
    @media_assigned_order = nil

    changes = attachment_changes["media"]
    assigned = changes.respond_to?(:blobs) ? changes.blobs.filter_map(&:id) : []
    current = media_attachments.reload.sort_by(&:id).map(&:blob_id)
    update_column(:media_order, (assigned & current) + (current - assigned))
  end

  def kind_unchanged
    errors.add(:kind, "non si può cambiare: un post resta un post e una storia resta una storia") if kind_changed?
  end

  def scheduled_time_in_future
    return if publish_at > Time.current

    errors.add(:publish_at, "per un post programmato deve essere nel futuro")
  end

  def media_are_images_or_videos
    media.each do |file|
      next if file.image? || file.video?

      errors.add(:media, "contiene #{file.filename}, che non è un'immagine né un video")
    end
  end
end
