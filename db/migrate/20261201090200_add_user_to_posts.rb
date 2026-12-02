require "bcrypt"

# Ogni post ha l'utente che l'ha creato (anche quando l'ha preparato Claude: conta chi l'ha creato nell'app).
#
# I post già presenti vanno a un primo utente, creato qui se non ce n'è nessuno: Michele Battistelli, con un'email
# provvisoria e una password a caso che nessuno conosce. Email e password vere si impostano dopo, da terminale:
#   bin/rails users:password EMAIL=amministratore@tinytales.local
class AddUserToPosts < ActiveRecord::Migration[8.1]
  FIRST_USER_EMAIL = "amministratore@tinytales.local"

  def up
    add_reference :posts, :user, foreign_key: true

    if select_value("SELECT COUNT(*) FROM posts").to_i.positive?
      user_id = select_value("SELECT id FROM users ORDER BY id LIMIT 1")
      user_id ||= insert(<<~SQL)
        INSERT INTO users (first_name, last_name, email, encrypted_password, created_at, updated_at)
        VALUES ('Michele', 'Battistelli', #{quote(FIRST_USER_EMAIL)},
                #{quote(BCrypt::Password.create(SecureRandom.hex(32)))}, NOW(), NOW())
      SQL
      execute "UPDATE posts SET user_id = #{Integer(user_id)}"
    end

    change_column_null :posts, :user_id, false
  end

  def down
    remove_reference :posts, :user
    execute "DELETE FROM users WHERE email = #{quote(FIRST_USER_EMAIL)}"
  end
end
