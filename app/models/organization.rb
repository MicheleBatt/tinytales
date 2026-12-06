# Un'organizzazione (una scuola, un ente) di cui l'app gestisce le pagine social.
# Post, brani della musicoteca e pagine social appartengono sempre a un'organizzazione.
#
# I social su cui pubblica sono le sue pagine social: una per piattaforma, ciascuna con le sue credenziali
# cifrate nel database. Un social è abilitato alla pubblicazione quando la sua pagina ha le credenziali.
#
# Un'organizzazione non si cancella mai davvero: «Elimina» la segna come eliminata (deleted) e sparisce dall'app,
# ma i suoi dati restano. Creandone una nuova con lo stesso nome si recupera quella, aggiornata con i dati nuovi.
#
# Il contesto (context_url) è da dove Claude impara a conoscere l'organizzazione per prepararne i post:
# una cartella sul disco (Claude può leggerla tutta, sottocartelle comprese) oppure un sito web
# (Claude può leggerne le pagine, anche con internet spento).
class Organization < ApplicationRecord
  # Niente SVG: può contenere script, e il logo viene mostrato nelle pagine dell'app.
  LOGO_TYPES = %w[image/png image/jpeg image/webp image/gif].freeze
  MAX_LOGO_SIZE = 10.megabytes

  # Dove può stare una cartella di contesto: dentro la home (nei test, una cartella temporanea).
  cattr_accessor :context_base, default: Dir.home

  has_many :social_pages, dependent: :restrict_with_error
  has_many :posts, dependent: :restrict_with_error
  has_many :music_tracks, dependent: :restrict_with_error
  has_many :assistant_conversations, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :members, through: :memberships, source: :user

  has_one_attached :logo

  # Le pagine social si compilano nello stesso form dell'organizzazione.
  accepts_nested_attributes_for :social_pages

  # La casella «Rimuovi il logo» del form di modifica.
  attribute :remove_logo, :boolean, default: false

  normalizes :name, with: ->(name) { name.squish }
  normalizes :email, with: ->(email) { email.strip.downcase.presence }
  normalizes :phone, with: ->(phone) { phone.squish.presence }
  normalizes :assistant_instructions, :report_preface, :communication_profile, with: ->(text) { text.strip.presence }
  normalizes :description, with: ->(text) { text.squish.presence }
  normalizes :context_url, with: ->(url) { url.strip.then { |u| u.start_with?("/") ? File.expand_path(u) : u }.presence }

  validates :name, presence: true
  # Da che giorno si sincronizzano nell'app i post pubblicati direttamente sui social (SocialImport): dalla creazione.
  before_create { self.social_sync_since ||= Date.current }
  validate :name_not_taken
  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_nil: true
  validates :phone, format: { with: /\A\+?[\d\s.\/-]{6,20}\z/, message: "non è un numero di telefono valido" }, allow_nil: true
  validate :logo_is_an_image
  validate :context_url_is_valid, if: :will_save_change_to_context_url?
  validates :assistant_instructions, :report_preface, length: { maximum: 20_000 }
  validates :communication_profile, length: { maximum: ContextAnalysis::MAX_SIZE }
  validates :description, length: { maximum: 150 }

  after_save :purge_logo, if: -> { remove_logo && !attachment_changes.key?("logo") }

  scope :by_name, -> { order(Arel.sql("lower(name)"), :id) }
  scope :active, -> { where(deleted: false) }

  # Per il form «Nuova organizzazione»: un'organizzazione nuova, oppure, se ce n'è una eliminata con lo stesso nome,
  # quella, con i dati nuovi e di nuovo attiva (con i suoi post, la sua musicoteca e le sue pagine social).
  # Non salva: lo fa chi la chiama.
  def self.new_or_restored(attributes)
    name = attributes[:name].to_s.squish
    organization = where(deleted: true).find_by("lower(name) = ?", name.downcase) if name.present?
    organization ||= new
    organization.assign_attributes(attributes)
    organization.deleted = false
    organization
  end

  def context_folder? = context_url.to_s.start_with?("/")
  def context_web? = context_url.to_s.match?(%r{\Ahttps?://}i)

  # La cartella di contesto sul disco, con il percorso reale; nil se il contesto non è una cartella o non c'è più.
  def context_root
    Pathname(context_url).realpath if context_folder? && File.directory?(context_url)
  end

  # I nomi del sito di contesto, con e senza «www.»: Claude può leggerne tutte le pagine con WebFetch.
  def context_hosts
    return [] unless context_web?

    host = URI.parse(context_url).host.to_s.downcase.delete_prefix("www.")
    host.match?(AssistantRunner::HOSTNAME) ? [ host, "www.#{host}" ] : []
  rescue URI::InvalidURIError
    []
  end

  # Le pagine social con le credenziali, cioè quelle su cui l'app può pubblicare.
  def publishing_pages = social_pages.select(&:connected?)

  # La pagina dell'organizzazione su un social (nil se non ce l'ha).
  def social_page(platform) = social_pages.find { |page| page.platform == platform.to_s }

  # Dal form arriva una pagina per social. Una pagina nuova lasciata del tutto vuota non si crea;
  # se l'organizzazione quel social ce l'ha già (succede recuperando un'organizzazione eliminata) si aggiorna quella.
  # Un token lasciato vuoto vuol dire «non cambiarlo»: il form non lo mostra mai.
  def social_pages_attributes=(attributes)
    list = attributes.respond_to?(:values) ? attributes.values : Array(attributes)
    list = list.filter_map do |page|
      page = page.to_h.symbolize_keys
      page.delete(:access_token) if page[:access_token].blank?
      page.delete(:id) if page[:id].present? && social_pages.none? { |existing| existing.id.to_s == page[:id].to_s }
      if page[:id].blank?
        existing = social_page(page[:platform])
        next if existing.nil? && SocialPage.blank_form?(page)

        page[:id] = existing.id if existing
      end
      page
    end
    super(list)
  end

  # «Elimina»: l'organizzazione sparisce dall'app, ma nel database resta tutto.
  def soft_delete! = update_attribute(:deleted, true)

  # Per i comandi da terminale (bin/rails social:facebook:connect ORGANIZZAZIONE=…): per id o per nome;
  # se ce n'è una sola, non serve indicarla. Le eliminate non si trovano.
  def self.lookup!(key)
    if key.present?
      active.find_by(id: key.to_s[/\A\d+\z/]) || active.find_by!("lower(name) = ?", key.to_s.squish.downcase)
    elsif active.count == 1
      active.first
    else
      raise ActiveRecord::RecordNotFound, "Indica l'organizzazione: ORGANIZZAZIONE=<id o nome>. " \
                                          "Ci sono: #{active.by_name.map { |o| "#{o.id} «#{o.name}»" }.join(', ')}."
    end
  end

  private

  # Il nome è unico fra tutte, anche le eliminate (che si recuperano proprio ricreandole con il loro nome).
  def name_not_taken
    return if name.blank?

    other = Organization.where.not(id:).find_by("lower(name) = ?", name.downcase)
    return unless other

    if other.deleted?
      errors.add(:name, "è di un'organizzazione eliminata: per recuperarla, creane una nuova con questo nome")
    else
      errors.add(:name, :taken)
    end
  end

  def logo_is_an_image
    return unless logo.attached?

    errors.add(:logo, "dev'essere un'immagine PNG, JPEG, WebP o GIF") unless LOGO_TYPES.include?(logo.content_type)
    errors.add(:logo, "è troppo grande: il massimo è 10 MB") if logo.byte_size > MAX_LOGO_SIZE
  end

  def context_url_is_valid
    return if context_url.blank?

    problem =
      if context_web? then "non è un indirizzo web valido" if context_hosts.empty? || URI.parse(context_url).userinfo
      elsif context_folder? then context_folder_problem
      else "dev'essere un indirizzo web (https://…) oppure il percorso completo di una cartella (/home/…)"
      end
    errors.add(:context_url, problem) if problem
  rescue URI::InvalidURIError
    errors.add(:context_url, "non è un indirizzo web valido")
  end

  # Claude potrà leggere tutta la cartella: niente cartelle di sistema, nascoste (~/.ssh, ~/.config…),
  # né l'app stessa o una cartella che la contiene.
  def context_folder_problem
    path = Pathname(context_url)
    return "la cartella non esiste" unless path.directory?
    return "la cartella non è leggibile" unless path.readable?

    real = path.realpath
    base = Pathname(context_base).realpath
    app = Rails.root.realpath
    if real == base || !real.to_s.start_with?(base.to_s.delete_suffix("/") + "/")
      "dev'essere una cartella dentro #{base}"
    elsif real.relative_path_from(base).each_filename.any? { |name| name.start_with?(".") }
      "non può essere una cartella nascosta, né stare dentro una cartella nascosta"
    elsif real == app || app.to_s.start_with?("#{real}/") || real.to_s.start_with?("#{app}/")
      "non può essere la cartella dell'app TinyTales, né contenerla o stare dentro"
    end
  end

  def purge_logo
    logo.purge_later if logo.attached?
    self.remove_logo = false
  end
end
