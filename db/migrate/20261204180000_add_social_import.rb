# I post pubblicati direttamente sulle pagine social, sincronizzati nell'app (SocialImport):
# - posts.origin: «tinytales» (creato nell'app) o «facebook» (pubblicato direttamente su Facebook);
# - posts.removed_from_social_at: un post nato nell'app ed eliminato direttamente dal social torna bozza, con questa data;
# - posts.user_id facoltativo: un post importato non ha un autore TinyTales;
# - organizations.social_sync_since: da quale giorno si sincronizzano i post dei social (la più vecchia fra la creazione
#   dell'organizzazione e il suo primo post: la Creola usava l'app da prima di diventare un'organizzazione);
# - social_pages.posts_synced_at: l'ultima sincronizzazione dei post di quella pagina.
class AddSocialImport < ActiveRecord::Migration[8.1]
  def up
    add_column :posts, :origin, :string, null: false, default: "tinytales"
    add_column :posts, :removed_from_social_at, :datetime
    change_column_null :posts, :user_id, true
    add_check_constraint :posts, "origin IN ('tinytales', 'facebook')", name: "posts_origin_valid"
    add_check_constraint :posts, "user_id IS NOT NULL OR origin <> 'tinytales'", name: "posts_user_unless_imported"
    add_column :organizations, :social_sync_since, :date
    add_column :social_pages, :posts_synced_at, :datetime

    execute <<~SQL.squish
      UPDATE organizations SET social_sync_since = LEAST(organizations.created_at::date,
        COALESCE((SELECT MIN(posts.created_at)::date FROM posts WHERE posts.organization_id = organizations.id), organizations.created_at::date))
    SQL
  end

  def down
    remove_column :social_pages, :posts_synced_at
    remove_column :organizations, :social_sync_since
    remove_check_constraint :posts, name: "posts_user_unless_imported"
    remove_check_constraint :posts, name: "posts_origin_valid"
    execute "DELETE FROM posts WHERE user_id IS NULL"
    change_column_null :posts, :user_id, false
    remove_column :posts, :removed_from_social_at
    remove_column :posts, :origin
  end
end
