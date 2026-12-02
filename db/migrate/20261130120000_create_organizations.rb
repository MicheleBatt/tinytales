# Le organizzazioni (scuole, enti) di cui l'app gestisce le pagine social. Il logo sta in Active Storage.
class CreateOrganizations < ActiveRecord::Migration[8.1]
  def change
    create_table :organizations do |t|
      t.string :name, null: false
      t.string :email
      t.string :phone

      t.timestamps
    end

    # Il nome è unico senza distinguere maiuscole e minuscole.
    add_index :organizations, "lower(name)", unique: true, name: "index_organizations_on_lower_name"
  end
end
