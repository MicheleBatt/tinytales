# Chi usa TinyTales: entra con email e password (Devise). Ogni post ricorda l'utente che l'ha creato,
# anche quando l'ha preparato Claude.
#
# Ruolo: nil (utente normale) oppure «admin», che vede e fa tutto. Un utente normale vede solo le organizzazioni
# a cui appartiene (memberships), da ospite o da editor; senza nessuna, non può entrare nell'app.
# I permessi sono tutti in Ability (cancancan).
#
# Niente registrazione dalla pagina d'accesso e niente recupero password per email:
# gli utenti si creano e le password si cambiano da terminale (bin/rails users:create, users:password).
class User < ApplicationRecord
  devise :database_authenticatable, :rememberable, :validatable

  ROLES = { "admin" => "Amministratore" }.freeze

  has_many :posts, dependent: :restrict_with_error
  has_many :memberships, dependent: :destroy
  has_many :organizations, through: :memberships

  # Le organizzazioni si impostano anche dal form dell'utente, nell'area «Utenti» degli amministratori.
  accepts_nested_attributes_for :memberships, allow_destroy: true

  normalizes :first_name, :last_name, with: ->(name) { name.squish }

  validates :first_name, :last_name, presence: true
  validates :role, inclusion: { in: ROLES.keys }, allow_nil: true

  normalizes :role, with: ->(role) { role.strip.presence }

  scope :by_name, -> { order(:last_name, :first_name, :id) }

  def full_name = "#{first_name} #{last_name}"

  def admin? = role == "admin"
  alias_method :admin, :admin? # per la casella «Amministratore» del form

  # La prima organizzazione a cui appartiene (per nome): la pagina iniziale dopo l'accesso sono i suoi post.
  def first_organization = Organization.active.where(id: memberships.select(:organization_id)).by_name.first

  # Il ruolo nell'organizzazione: «editor», «guest», oppure nil se non ne fa parte.
  def role_in(organization) = memberships.find { |m| m.organization_id == organization.id }&.role

  # Devise: si entra solo da admin o da membro di almeno un'organizzazione non eliminata. Vale anche per chi è già
  # dentro: se perde l'ultima appartenenza, alla richiesta successiva esce.
  def active_for_authentication?
    super && (admin? || Organization.active.where(id: memberships.select(:organization_id)).exists?)
  end

  def inactive_message = admin? ? super : :no_membership

  # La modifica dalla pagina «Il mio account». Nome e cognome si cambiano liberamente; per cambiare email o password
  # serve la password attuale (se qualcuno trovasse il computer aperto, non potrebbe prendersi l'account).
  # Una nuova password lasciata vuota vuol dire «non cambiarla».
  def update_account(params)
    params = params.to_h.symbolize_keys
    current_password = params.delete(:current_password).to_s
    current_password_ok = valid_password?(current_password) # prima di assegnare quella nuova, che la sostituirebbe
    params.except!(:password, :password_confirmation) if params[:password].blank?
    assign_attributes(params)

    if (will_save_change_to_email? || params.key?(:password)) && !current_password_ok
      valid?
      errors.add(:current_password, current_password.empty? ? :blank : "non è corretta")
      return false
    end
    save
  end

  def password_changed? = saved_change_to_encrypted_password?
end
