# Gli utenti dell'app, con Devise: si entra con email e password (salvata cifrata con bcrypt, mai in chiaro).
# Moduli usati: accesso con email e password, «ricordami», controlli su email e password.
class CreateUsers < ActiveRecord::Migration[8.1]
  def change
    create_table :users do |t|
      t.string :first_name, null: false
      t.string :last_name, null: false

      # Devise: accesso con email e password
      t.string :email, null: false, default: ""
      t.string :encrypted_password, null: false, default: ""

      # Devise: «ricordami»
      t.datetime :remember_created_at

      t.timestamps
    end

    # Devise salva l'email sempre in minuscolo: basta un indice semplice.
    add_index :users, :email, unique: true
  end
end
