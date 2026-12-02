# Le organizzazioni non si cancellano mai davvero: «Elimina» le segna come eliminate,
# e ricreandone una con lo stesso nome torna quella di prima, con i suoi post e la sua musicoteca.
class AddDeletedToOrganizations < ActiveRecord::Migration[8.1]
  def change
    add_column :organizations, :deleted, :boolean, default: false, null: false
  end
end
