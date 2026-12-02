require "test_helper"

# «Il mio account»: scheda e modifica dell'utente, menu nella testata, password visibile a richiesta.
class UsersTest < ActionDispatch::IntegrationTest
  setup { @michele = users(:michele) }

  test "nella testata il nome è un menu con «Il mio account» ed «Esci»" do
    get organizations_path
    assert_select "details.menu-utente[data-controller=dropdown] summary", text: "Michele Battistelli"
    assert_select "details.menu-utente .menu-utente-voci a[href=?]", user_path(@michele), text: "Il mio account"
    assert_select "details.menu-utente form.form-esci[action=?] button", destroy_user_session_path, text: "Esci"
  end

  test "la scheda mostra i dati e gli ultimi post creati, mai la password" do
    get user_path(@michele)
    assert_response :success
    assert_select "h1", text: "Michele Battistelli"
    assert_select ".dati-organizzazione dd", text: "michele@esempio.it"
    assert_select ".elenco-post-utente li", count: [ @michele.posts.count, 5 ].min
    assert_select "a[href=?]", edit_user_path(@michele), text: "Modifica"
    assert_no_match(/encrypted_password|\$2a\$/, response.body)
  end

  test "l'account di un altro non si vede e non si modifica" do
    get organizations_path # prima una pagina normale: così il cookie dell'accesso è salvato
    other = users(:maestra)
    get user_path(other)
    assert_response :not_found
    get edit_user_path(other)
    assert_response :not_found
    patch user_path(other), params: { user: { first_name: "Presa" } }
    assert_response :not_found
    assert_equal "Anna", other.reload.first_name
  end

  test "nome e cognome si cambiano senza password; email e password chiedono quella attuale" do
    patch user_path(@michele), params: { user: { first_name: " Michele  Maria ", last_name: "Battistelli", email: @michele.email,
                                                 current_password: "", password: "", password_confirmation: "" } }
    assert_redirected_to user_path(@michele)
    assert_equal "Michele Maria", @michele.reload.first_name

    patch user_path(@michele), params: { user: { email: "nuova@esempio.it", current_password: "" } }
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: "Password attuale: campo obbligatorio"
    patch user_path(@michele), params: { user: { email: "nuova@esempio.it", current_password: "sbagliata" } }
    assert_select ".avviso-ritardo li", text: "Password attuale: non è corretta"
    assert_equal "michele@esempio.it", @michele.reload.email

    patch user_path(@michele), params: { user: { email: "Nuova@Esempio.it", current_password: "password-di-prova" } }
    assert_redirected_to user_path(@michele)
    assert_equal "nuova@esempio.it", @michele.reload.email
  end

  test "cambiando password si resta dentro, e la nuova password funziona" do
    patch user_path(@michele), params: { user: { password: "corta", password_confirmation: "corta", current_password: "password-di-prova" } }
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: /Nuova password: troppo corta/

    patch user_path(@michele), params: { user: { password: "una-nuova-password", password_confirmation: "diversa-diversa", current_password: "password-di-prova" } }
    assert_select ".avviso-ritardo li", text: /Conferma della nuova password: non coincide/

    patch user_path(@michele), params: { user: { password: "una-nuova-password", password_confirmation: "una-nuova-password",
                                                 current_password: "password-di-prova" } }
    assert_redirected_to user_path(@michele)
    follow_redirect!
    assert_select ".avviso-ok", text: "Account aggiornato, con la nuova password."
    get organizations_path
    assert_response :success, "dopo il cambio di password si resta dentro"
    assert @michele.reload.valid_password?("una-nuova-password")
  end

  test "i campi password hanno il pulsante per vederla in chiaro, anche nella pagina d'accesso" do
    get edit_user_path(@michele)
    assert_select "[data-controller=password-visibility]", count: 3
    assert_select "[data-controller=password-visibility] input[type=password][data-password-visibility-target=input]", count: 3
    assert_select "button.mostra-password[aria-label='Mostra la password'][aria-pressed=false]", count: 3

    sign_out :user
    get new_user_session_path
    assert_select "[data-controller=password-visibility] input[type=password][name='user[password]']"
    assert_select "[data-controller=password-visibility] button.mostra-password"
  end
end
