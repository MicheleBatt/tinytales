# L'appartenenza di un utente a un'organizzazione, con il suo ruolo:
# - guest (ospite): vede tutti i contenuti dell'organizzazione, ma non crea né modifica niente;
# - editor: crea e modifica i contenuti (post, musicoteca, Claude) e aggiunge o toglie i membri.
class Membership < ApplicationRecord
  ROLES = { "guest" => "Ospite", "editor" => "Editor" }.freeze

  belongs_to :user
  belongs_to :organization

  # La casella «membro» del form dell'utente (area «Utenti»): le righe delle organizzazioni di cui non è membro.
  attribute :member, :boolean, default: true

  validates :role, inclusion: { in: ROLES.keys }
  validates :user_id, uniqueness: { scope: :organization_id, message: "fa già parte dell'organizzazione" }

  scope :by_user_name, -> { joins(:user).order("users.last_name", "users.first_name", :id) }

  def editor? = role == "editor"
  def role_label = ROLES.fetch(role, role)
end
