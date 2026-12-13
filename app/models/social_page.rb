# La pagina di un'organizzazione su un social (Facebook o Instagram), con le credenziali per pubblicarci.
# Per Instagram external_id è l'id dell'account Instagram professionale e access_token è il token della pagina Facebook
# a cui l'account è collegato (lo salva bin/rails social:facebook:connect, insieme a quello della pagina Facebook).
# Ogni organizzazione ha al più una pagina per social. Per un nuovo social basta aggiungerlo a PLATFORMS
# e creare la pagina.
class SocialPage < ApplicationRecord
  PLATFORMS = {
    "facebook" => "Facebook",
    "instagram" => "Instagram"
  }.freeze

  belongs_to :organization
  has_many :publications, dependent: :restrict_with_error
  has_many :posts, through: :publications
  # Le statistiche della pagina giorno per giorno (follower, visualizzazioni…), per i grafici della scheda dell'organizzazione.
  has_many :page_metrics, class_name: "SocialPageMetric", dependent: :delete_all
  # Gli obiettivi dei piani editoriali su questa pagina: finché ce ne sono, la pagina non si cancella.
  has_many :editorial_plan_goals, dependent: :restrict_with_error

  # Il token per pubblicare sulla pagina: cifrato nel database, non compare mai nei log.
  encrypts :access_token
  self.filter_attributes += [ :access_token ]

  normalizes :name, :url, :external_id, :access_token, with: ->(value) { value.strip.presence }

  # Con le credenziali salvate la pagina è collegata: il social è abilitato alla pubblicazione per l'organizzazione.
  def connected? = external_id.present? && access_token.present?

  # La casella «Abilitata» del form dell'organizzazione. Togliendola si cancella il token: la pagina resta,
  # con i suoi post, ma l'app non ci pubblica più. Mettendola servono id della pagina e token.
  def enabled = @enabled.nil? ? connected? : @enabled
  alias_method :enabled?, :enabled

  def enabled=(value)
    @enabled = ActiveModel::Type::Boolean.new.cast(value)
    self.access_token = nil if @enabled == false # così la pagina risulta modificata e viene salvata
  end

  # Una pagina nuova del form dell'organizzazione lasciata del tutto vuota: non va creata.
  def self.blank_form?(attributes)
    attributes.values_at(:name, :url, :external_id, :access_token).all?(&:blank?) &&
      !ActiveModel::Type::Boolean.new.cast(attributes[:enabled])
  end

  # Il freno sulle statistiche: vicino ai limiti di chiamate del social, per un po' non si chiedono.
  def metrics_paused?(now = Time.current) = metrics_paused_until.present? && metrics_paused_until > now

  validates :name, :url, presence: true
  validates :url, uniqueness: true
  validates :platform, inclusion: { in: PLATFORMS.keys }, uniqueness: { scope: :organization_id }
  validate :platform_unchanged, on: :update
  validate :credentials_present, if: -> { @enabled }

  before_validation { self.access_token = nil if @enabled == false } # anche se il token arriva dopo la casella

  scope :by_name, -> { order(:platform, :name) }

  def self.ransackable_attributes(_auth_object = nil)
    %w[id name platform]
  end

  def self.ransackable_associations(_auth_object = nil)
    []
  end

  def platform_label = PLATFORMS.fetch(platform, platform)

  private

  def platform_unchanged
    errors.add(:platform, "non si può cambiare") if platform_changed?
  end

  def credentials_present
    errors.add(:platform, "non è ancora disponibile per la pubblicazione") unless SocialPublishers::PLATFORMS.include?(platform)
    errors.add(:external_id, :blank) if external_id.blank?
    errors.add(:access_token, :blank) if access_token.blank?
  end
end
