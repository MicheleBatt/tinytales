# Il contesto dell'organizzazione per Claude: una cartella sul disco o un sito web da cui parte
# per conoscerla (informazioni, pagine, immagini, video) e preparare i post.
class AddContextUrlToOrganizations < ActiveRecord::Migration[8.1]
  def change
    add_column :organizations, :context_url, :string
  end
end
