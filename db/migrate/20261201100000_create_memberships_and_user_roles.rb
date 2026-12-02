# Chi appartiene a quale organizzazione, e con che ruolo:
# - guest (ospite): vede tutti i contenuti dell'organizzazione, ma non crea né modifica niente;
# - editor: crea e modifica i contenuti (post, musicoteca, Claude) e aggiunge o toglie i membri.
# In più, users.role: nil (utente normale) oppure "admin" (vede e fa tutto, crea ed elimina le organizzazioni).
# Si entra nell'app solo se si è admin o si appartiene ad almeno un'organizzazione.
#
# Gli utenti già presenti diventano admin, così nessuno resta chiuso fuori.
class CreateMembershipsAndUserRoles < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :role, :string
    add_check_constraint :users, "role IS NULL OR role = 'admin'", name: "users_role_check"

    create_table :memberships do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :organization, null: false, foreign_key: true
      t.string :role, null: false, default: "guest"

      t.timestamps
    end
    add_index :memberships, %i[organization_id user_id], unique: true
    add_check_constraint :memberships, "role IN ('guest', 'editor')", name: "memberships_role_check"

    reversible do |dir|
      dir.up { execute "UPDATE users SET role = 'admin'" }
    end
  end
end
