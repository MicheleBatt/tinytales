# Una casella del calendario di un piano editoriale: un contenuto previsto da Claude (giorno e ora, social, formato,
# rubrica e idea). Mentre il piano è in corso si collega al post che la realizza: lo si prepara dalla casella
# («Prepara il contenuto», con Claude nella chat del post) oppure si collega un post che c'è già.
#
# Lo stato viene dal post collegato: pubblicato, programmato, in preparazione (bozza); senza post la casella è
# da preparare o, passato il giorno, saltata.
class EditorialPlanSlot < ApplicationRecord
  # formato => [nome, tipo di post, che cosa vuol dire]
  FORMATS = {
    "foto" => [ "Foto", "post", "un post con una foto o grafica" ],
    "album" => [ "Più foto", "post", "un post con più foto o grafiche: album su Facebook, carosello su Instagram" ],
    "video" => [ "Video", "post", "un post con un video: su Instagram esce come reel" ],
    "testo" => [ "Solo testo", "post", "un post di solo testo (solo Facebook: Instagram vuole sempre un'immagine o un video)" ],
    "storia" => [ "Storia", "story", "una storia: una o più immagini o video verticali, visibile 24 ore" ]
  }.freeze
  STATES = { "published" => "Pubblicato", "scheduled" => "Programmato", "draft" => "In preparazione",
             "missed" => "Saltato", "todo" => "Da preparare" }.freeze

  belongs_to :editorial_plan
  belongs_to :post, optional: true

  normalizes :rubric, with: ->(text) { text.squish.presence }
  normalizes :idea, with: ->(text) { text.strip }

  validates :publish_at, :idea, presence: true
  validates :format, inclusion: { in: FORMATS.keys }
  validates :post_id, uniqueness: true, allow_nil: true
  validate :platforms_known
  validate :post_of_same_organization

  scope :chronological, -> { order(:publish_at, :id) }

  def format_label = FORMATS.fetch(format).first
  def kind = FORMATS.fetch(format).second
  def story? = kind == "story"
  def platform_labels = platforms.map { |p| SocialPage::PLATFORMS.fetch(p, p) }

  def state(now = Time.current)
    return post.status if post
    publish_at.to_date < now.to_date ? "missed" : "todo"
  end

  def state_label(now = Time.current) = STATES.fetch(state(now))

  # Il titolo del post che nasce dalla casella.
  def post_title = (rubric ? "#{rubric}: #{idea.truncate(60, separator: ' ')}" : idea.truncate(80, separator: ' '))

  # Le pagine dell'organizzazione su cui esce, fra quelle collegate.
  def social_pages = editorial_plan.organization.social_pages.select { |page| platforms.include?(page.platform) }

  # I post che si possono collegare a una casella di quel tipo (post o storia): dell'app, non già collegati a un'altra
  # casella (except: la casella stessa), e non pubblicati prima del piano.
  def self.candidate_posts(plan, kind, except: nil)
    linked = where.not(post_id: nil).where.not(id: except&.id).select(:post_id)
    plan.organization.posts.where(origin: "tinytales", kind:).where.not(id: linked)
        .where("posts.status <> 'published' OR posts.publish_at >= ?", plan.starts_on.beginning_of_day)
        .order(Arel.sql("posts.publish_at IS NULL, posts.publish_at"), :id).limit(100)
  end

  # In una riga, per Claude.
  def describe
    "#{publish_at.strftime('%Y-%m-%d %H:%M')} · #{platforms.join('+')} · #{format}#{" · rubrica «#{rubric}»" if rubric} · #{idea}"
  end

  private

  def platforms_known
    errors.add(:platforms, "mancano") if platforms.blank?
    unknown = platforms - SocialPage::PLATFORMS.keys
    errors.add(:platforms, "sconosciuti: #{unknown.join(', ')}") if unknown.any?
  end

  def post_of_same_organization
    errors.add(:post, "è di un'altra organizzazione") if post && editorial_plan && post.organization_id != editorial_plan.organization_id
  end
end
