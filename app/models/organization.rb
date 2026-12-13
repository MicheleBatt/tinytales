# Un'organizzazione (una scuola, un ente) di cui l'app gestisce le pagine social.
# Post, brani della musicoteca e pagine social appartengono sempre a un'organizzazione.
#
# I social su cui pubblica sono le sue pagine social: una per piattaforma, ciascuna con le sue credenziali
# cifrate nel database. Un social è abilitato alla pubblicazione quando la sua pagina ha le credenziali.
#
# Un'organizzazione non si cancella mai davvero: «Elimina» la segna come eliminata (deleted) e sparisce dall'app,
# ma i suoi dati restano. Creandone una nuova con lo stesso nome si recupera quella, aggiornata con i dati nuovi.
#
# Il contesto (context_urls) è da dove Claude impara a conoscere l'organizzazione per prepararne i post:
# un elenco, anche vuoto, di siti web, cartelle e file sul disco, mescolati come si vuole. Claude legge tutto:
# le cartelle con tutte le sottocartelle, i file, e le pagine dei siti (anche con internet spento), da cui
# l'app gli scarica anche foto e video.
#
# Due immagini, entrambe a disposizione di Claude per grafiche e video:
# - l'icona (icon): il simbolo, quello della testata dell'app e del report PDF;
# - il logo (logo): il logo completo, con l'eventuale nome e payoff.
class Organization < ApplicationRecord
  # Niente SVG: può contenere script, e icona e logo vengono mostrati nelle pagine dell'app.
  IMAGE_TYPES = %w[image/png image/jpeg image/webp image/gif].freeze
  MAX_IMAGE_SIZE = 10.megabytes
  IMAGES = { icon: "L'icona", logo: "Il logo" }.freeze
  # Al massimo tanti indirizzi di contesto: ognuno diventa un permesso per Claude.
  MAX_CONTEXT_URLS = 50
  # Un elemento del contesto: kind è :sito, :cartella, :file oppure :mancante (un percorso che non c'è più).
  ContextSource = Data.define(:url, :kind, :path) do
    def site? = kind == :sito
    def local? = %i[cartella file].include?(kind)
  end

  # Dove può stare una cartella di contesto: dentro la home (nei test, una cartella temporanea).
  cattr_accessor :context_base, default: Dir.home

  has_many :social_pages, dependent: :restrict_with_error
  has_many :posts, dependent: :restrict_with_error
  has_many :music_tracks, dependent: :restrict_with_error
  has_many :editorial_plans, dependent: :restrict_with_error
  has_many :assistant_conversations, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :members, through: :memberships, source: :user

  has_one_attached :icon
  has_one_attached :logo

  # Le pagine social si compilano nello stesso form dell'organizzazione.
  accepts_nested_attributes_for :social_pages

  # Le caselle «Rimuovi l'icona» e «Rimuovi il logo» del form di modifica.
  attribute :remove_icon, :boolean, default: false
  attribute :remove_logo, :boolean, default: false

  normalizes :name, with: ->(name) { name.squish }
  normalizes :email, with: ->(email) { email.strip.downcase.presence }
  normalizes :phone, with: ->(phone) { phone.squish.presence }
  normalizes :assistant_instructions, :report_preface, :communication_profile, with: ->(text) { text.strip.presence }
  normalizes :description, :payoff, with: ->(text) { text.squish.presence }
  normalizes :context_urls, with: ->(urls) { Array(urls).filter_map { |url| Organization.normalize_context_url(url) }.uniq }

  validates :name, presence: true
  # Da che giorno si sincronizzano nell'app i post pubblicati direttamente sui social (SocialImport): dalla creazione.
  before_create { self.social_sync_since ||= Date.current }
  validate :name_not_taken
  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_nil: true
  validates :phone, format: { with: /\A\+?[\d\s.\/-]{6,20}\z/, message: "non è un numero di telefono valido" }, allow_nil: true
  validate :images_are_images
  validate :context_urls_are_valid, if: :will_save_change_to_context_urls?
  validates :assistant_instructions, :report_preface, length: { maximum: 20_000 }
  validates :communication_profile, length: { maximum: ContextAnalysis::MAX_SIZE }
  validates :description, :payoff, length: { maximum: 150 }

  after_save :purge_removed_images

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

  # Un indirizzo di contesto come si salva: un sito così com'è; un percorso (anche «~/…» o «file:///…») completo,
  # senza la barra finale. Le righe vuote si scartano.
  def self.normalize_context_url(url)
    url = url.to_s.strip
    return if url.empty?

    url = URI::RFC2396_PARSER.unescape(url.sub(%r{\Afile://(localhost)?}i, "")) if url.match?(%r{\Afile://}i)
    url.start_with?("/", "~/") || url == "~" ? File.expand_path(url) : url
  end

  def self.web_url?(url) = url.to_s.match?(%r{\Ahttps?://}i)

  # I nomi di un sito, con e senza «www.» (vuoto se l'indirizzo non è un sito valido).
  def self.site_hosts(url)
    return [] unless web_url?(url)

    host = URI.parse(url).host.to_s.downcase.delete_prefix("www.")
    host.match?(AssistantRunner::HOSTNAME) ? [ host, "www.#{host}" ] : []
  rescue URI::InvalidURIError
    []
  end

  # Gli elementi del contesto, nell'ordine del form, con il percorso reale di cartelle e file.
  def context_sources
    context_urls.map do |url|
      next ContextSource.new(url:, kind: :sito, path: nil) if self.class.web_url?(url)

      path = Pathname(url)
      real = path.realpath if path.absolute? && path.exist?
      kind = if real&.directory? then :cartella
             elsif real&.file? then :file
             else :mancante
             end
      ContextSource.new(url:, kind:, path: real)
    rescue SystemCallError
      ContextSource.new(url:, kind: :mancante, path: nil)
    end
  end

  def context? = context_urls.any?

  # Le cartelle e i file del contesto che ci sono davvero, con il percorso reale: Claude può leggerli tutti.
  def context_folders = context_sources.select { |source| source.kind == :cartella }.map(&:path)
  def context_files = context_sources.select { |source| source.kind == :file }.map(&:path)
  def context_paths = context_sources.select(&:local?).map(&:path)

  # I siti del contesto e tutti i loro nomi, con e senza «www.»: Claude può leggerne le pagine con WebFetch.
  def context_sites = context_urls.select { |url| self.class.web_url?(url) }
  def context_hosts = context_sites.flat_map { |url| self.class.site_hosts(url) }.uniq

  # Un file sta nel contesto se è uno dei file indicati o sta dentro una delle cartelle (percorso reale).
  def context_path?(real)
    real = real.to_s
    context_files.any? { |file| file.to_s == real } || context_folders.any? { |folder| real.start_with?("#{folder}/") }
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

  def images_are_images
    IMAGES.each do |name, label|
      image = public_send(name)
      next unless image.attached?

      errors.add(name, "dev'essere un'immagine PNG, JPEG, WebP o GIF") unless IMAGE_TYPES.include?(image.content_type)
      errors.add(name, "è troppo grande: il massimo è 10 MB") if image.byte_size > MAX_IMAGE_SIZE
    end
  end

  # Ogni indirizzo per conto suo: l'errore dice quale non va e perché.
  def context_urls_are_valid
    if context_urls.size > MAX_CONTEXT_URLS
      errors.add(:context_urls, "sono troppi: al massimo #{MAX_CONTEXT_URLS}")
      return
    end

    context_urls.each do |url|
      problem = if self.class.web_url?(url) then context_site_problem(url)
                elsif url.start_with?("/") then context_path_problem(url)
                else "dev'essere un indirizzo web (https://…) oppure il percorso completo di una cartella o di un file (/home/…)"
                end
      errors.add(:context_urls, "«#{url}» #{problem}") if problem
    end
  end

  def context_site_problem(url)
    "non è un indirizzo web valido" if self.class.site_hosts(url).empty? || URI.parse(url).userinfo
  rescue URI::InvalidURIError
    "non è un indirizzo web valido"
  end

  # Claude potrà leggere tutto: niente cartelle o file di sistema, nascosti (~/.ssh, ~/.config, .env…),
  # né l'app stessa o una cartella che la contiene. Un file system remoto va montato dentro la home.
  def context_path_problem(url)
    path = Pathname(url)
    return "non esiste (né cartella né file)" unless path.exist?

    return "non è leggibile" unless path.readable?

    real = path.realpath
    base = Pathname(context_base).realpath
    app = Rails.root.realpath
    if real == base || !real.to_s.start_with?(base.to_s.delete_suffix("/") + "/")
      "dev'essere una cartella o un file dentro #{base}"
    elsif real.relative_path_from(base).each_filename.any? { |name| name.start_with?(".") }
      "non può essere nascosto, né stare dentro una cartella nascosta"
    elsif real == app || app.to_s.start_with?("#{real}/") || real.to_s.start_with?("#{app}/")
      "non può essere la cartella dell'app TinyTales, né contenerla o stare dentro"
    end
  end

  # «Rimuovi»: solo se nello stesso salvataggio non se n'è scelta una nuova.
  def purge_removed_images
    { icon: remove_icon, logo: remove_logo }.each do |name, remove|
      next unless remove && !attachment_changes.key?(name.to_s)

      image = public_send(name)
      image.purge_later if image.attached?
    end
    self.remove_icon = self.remove_logo = false
  end
end
