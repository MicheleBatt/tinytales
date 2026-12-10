# La pubblicazione su Instagram:
# - posts.origin può essere anche «instagram»: un post pubblicato direttamente su Instagram e importato (SocialImport);
# - publications.remote_permalink: l'indirizzo del post sul social, quando il social lo dà (Instagram: instagram.com/p/…),
#   perché dall'id non si ricava;
# - publications.missed_at: un post programmato che l'app doveva pubblicare lei (Instagram, e le storie) e che non è
#   uscito perché all'ora stabilita l'app era spenta. Non si pubblica in ritardo: resta segnato, e decide la persona.
class AddInstagramPublishing < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :posts, name: "posts_origin_valid"
    add_check_constraint :posts, "origin IN ('tinytales', 'facebook', 'instagram')", name: "posts_origin_valid"
    add_column :publications, :remote_permalink, :string
    add_column :publications, :missed_at, :datetime
  end

  def down
    remove_column :publications, :missed_at
    remove_column :publications, :remote_permalink
    execute "DELETE FROM posts WHERE origin = 'instagram'"
    remove_check_constraint :posts, name: "posts_origin_valid"
    add_check_constraint :posts, "origin IN ('tinytales', 'facebook')", name: "posts_origin_valid"
  end
end
