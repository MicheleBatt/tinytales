require "test_helper"

# L'accesso a TinyTales (Devise): tutta l'app è riservata, si entra con email e password.
class AuthenticationTest < ActionDispatch::IntegrationTest
  setup { sign_out :user }

  test "senza accesso ogni pagina porta a «Entra», e dopo l'accesso si torna dove si voleva andare" do
    get organization_posts_path(organizations(:creola))
    assert_redirected_to new_user_session_path

    [ root_path, organizations_path, new_organization_post_path(organizations(:creola)),
      organization_music_tracks_path(organizations(:creola)) ].each do |path|
      get path
      assert_redirected_to new_user_session_path, path
    end
    post organization_post_suggestions_path(organizations(:creola)), params: { token: SecureRandom.uuid }
    assert_response :redirect
    post organization_analysis_path(organizations(:creola))
    assert_response :redirect

    get organization_music_tracks_path(organizations(:creola))
    post user_session_path, params: { user: { email: " Michele@Esempio.IT ", password: "password-di-prova" } }
    assert_redirected_to organization_music_tracks_path(organizations(:creola))
    follow_redirect!
    assert_response :success
    assert_select ".menu-utente summary", text: "Michele Battistelli"
    assert_select ".menu-utente form.form-esci button", text: "Esci"
  end

  test "la pagina d'accesso: email, password e «Ricordami», niente registrazione né recupero per email" do
    get new_user_session_path
    assert_response :success
    assert_select "input[type=email][name='user[email]']"
    assert_select "input[type=password][name='user[password]']"
    assert_select "input[type=checkbox][name='user[remember_me]']"
    assert_select ".link-pagine a", { count: 0 }, "senza accesso la testata non ha link"
    assert_select "a[href*=sign_up], a[href*=password]", count: 0
    assert_not Rails.application.routes.url_helpers.respond_to?(:new_user_registration_path)
    assert_not Rails.application.routes.url_helpers.respond_to?(:new_user_password_path)
  end

  test "con la password sbagliata non si entra, e il messaggio non dice se l'email esiste" do
    post user_session_path, params: { user: { email: "michele@esempio.it", password: "sbagliata-sbagliata" } }
    assert_response :unprocessable_content
    assert_select ".avviso", text: "Email o password non corrette."
    post user_session_path, params: { user: { email: "nessuno@esempio.it", password: "sbagliata-sbagliata" } }
    assert_select ".avviso", text: "Email o password non corrette."

    get organizations_path
    assert_redirected_to new_user_session_path
  end

  test "«Esci» chiude l'accesso" do
    sign_in users(:michele)
    get organizations_path
    assert_response :success
    delete destroy_user_session_path
    assert_redirected_to root_path
    get organizations_path
    assert_redirected_to new_user_session_path
  end

  test "un post nuovo è dell'utente che lo crea, e l'utente non si sceglie dal form" do
    sign_in users(:maestra)
    get organization_posts_path(organizations(:creola)) # prima una pagina normale: così il cookie dell'accesso è salvato
    assert_difference("Post.count") do
      post organization_posts_path(organizations(:creola)), params: { post: { title: "Festa dei nonni", user_id: users(:michele).id } }
    end
    created = Post.order(:id).last
    assert_equal users(:maestra), created.user
    follow_redirect!
    assert_select ".scheda-autore", text: "creato da Anna Rossi"
  end
end
