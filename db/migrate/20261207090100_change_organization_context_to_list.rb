# Il contesto di un'organizzazione non è più un solo indirizzo, ma un elenco (anche vuoto) di siti web,
# cartelle e file, mescolati come si vuole.
class ChangeOrganizationContextToList < ActiveRecord::Migration[8.1]
  def up
    add_column :organizations, :context_urls, :string, array: true, default: [], null: false
    execute "UPDATE organizations SET context_urls = ARRAY[context_url] WHERE context_url IS NOT NULL AND context_url <> ''"
    remove_column :organizations, :context_url
  end

  def down
    add_column :organizations, :context_url, :string
    execute "UPDATE organizations SET context_url = context_urls[1]"
    remove_column :organizations, :context_urls
  end
end
