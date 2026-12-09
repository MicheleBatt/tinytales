# Post e storie nella stessa tabella: kind dice che cosa è il record. Una storia non ha testo,
# solo immagini e video, che sul social escono uno dopo l'altro. I record già presenti sono tutti post.
class AddKindToPosts < ActiveRecord::Migration[8.1]
  def change
    add_column :posts, :kind, :string, null: false, default: "post"
    add_index :posts, :kind
    add_check_constraint :posts, "kind IN ('post', 'story')", name: "posts_kind_valid"
    # Una storia non ha testo da pubblicare.
    add_check_constraint :posts, "kind <> 'story' OR body = ''", name: "posts_story_without_body"
  end
end
