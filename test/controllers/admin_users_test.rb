require "test_helper"

# L'area «Utenti» degli amministratori: elenco, creazione e modifica degli utenti, con le loro organizzazioni
# (form annidato), e il menu dell'utente con le sue organizzazioni.
class AdminUsersTest < ActionDispatch::IntegrationTest
  setup do
    @creola = organizations(:creola)
    @san_michele = organizations(:san_michele)
  end

  def membership_rows(user)
    get edit_admin_user_path(user)
    css_select(".riga-appartenenza").map { |row| row.at("span").text }
  end

  test "l'elenco mostra tutti gli utenti con ruolo e organizzazioni" do
    get admin_users_path
    assert_response :success
    assert_select ".riga-utente", count: User.count
    assert_select "##{dom_id(users(:michele))} .pill", text: "Amministratore"
    assert_select "##{dom_id(users(:maestra))} .pill", text: "#{@creola.name} · editor"
    assert_select "##{dom_id(users(:ospite))} .pill", text: "#{@creola.name} · ospite"
    assert_select "##{dom_id(users(:esterna))} .pill", text: "nessuna: non può entrare"
    assert_select "a[href=?]", edit_admin_user_path(users(:maestra)), text: "Modifica"
    assert_select "a[href=?]", new_admin_user_path
  end

  test "solo gli amministratori ci entrano" do
    sign_out :user
    sign_in users(:maestra)
    get organization_posts_path(@creola) # prima una pagina normale: così il cookie dell'accesso è salvato
    assert_select ".menu-utente a[href=?]", admin_users_path, count: 0
    assert_select ".menu-utente a[href=?]", organizations_path, count: 0
    [ admin_users_path, new_admin_user_path, edit_admin_user_path(users(:ospite)) ].each do |path|
      get path
      assert_response :not_found, "per chi non è admin l'area non esiste: #{path}"
    end
    patch admin_user_path(users(:ospite)), params: { user: { first_name: "Preso" } }
    assert_response :not_found
    assert_equal "Paolo", users(:ospite).reload.first_name
  end

  test "la modifica: dati e password senza chiedere quella attuale, e le organizzazioni nel form annidato" do
    assert_equal [ @creola.name, @san_michele.name ], membership_rows(users(:maestra)), "una riga per ogni organizzazione"
    assert_select "input[type=checkbox][name*=member][checked]", count: 1
    rows = css_select(".riga-appartenenza")
    creola_id = rows.first.at("input[name$='[id]']")&.[]("value") || css_select("input[name='user[memberships_attributes][0][id]']").first["value"]

    patch admin_user_path(users(:maestra)), params: { user: {
      first_name: "Anna Maria", last_name: "Rossi", email: "anna.maria@esempio.it", admin: "0",
      password: "nuova-password-anna", password_confirmation: "nuova-password-anna",
      memberships_attributes: {
        "0" => { id: creola_id, organization_id: @creola.id, member: "1", role: "guest" },
        "1" => { organization_id: @san_michele.id, member: "1", role: "editor" }
      }
    } }
    assert_redirected_to admin_users_path
    anna = users(:maestra).reload
    assert_equal [ "Anna Maria", "anna.maria@esempio.it" ], [ anna.first_name, anna.email ]
    assert anna.valid_password?("nuova-password-anna")
    assert_equal "guest", anna.role_in(@creola)
    assert_equal "editor", anna.role_in(@san_michele)

    patch admin_user_path(anna), params: { user: { first_name: "Anna Maria", password: "",
      memberships_attributes: { "0" => { id: anna.memberships.find_by(organization: @creola).id, member: "0", role: "guest" } } } }
    assert_nil anna.reload.role_in(@creola), "togliendo la casella l'appartenenza sparisce"
    assert anna.valid_password?("nuova-password-anna"), "password vuota: invariata"
  end

  test "creare un utente, con la sua organizzazione; gli errori restano nel form" do
    assert_difference("User.count") do
      post admin_users_path, params: { user: {
        first_name: "Luca", last_name: "Bianchi", email: "luca.bianchi@esempio.it", admin: "0",
        password: "password-di-luca", password_confirmation: "password-di-luca",
        memberships_attributes: { "0" => { organization_id: @san_michele.id, member: "1", role: "editor" },
                                  "1" => { organization_id: @creola.id, member: "0", role: "guest" } }
      } }
    end
    luca = User.find_by(email: "luca.bianchi@esempio.it")
    assert_equal "editor", luca.role_in(@san_michele)
    assert_nil luca.role_in(@creola)
    assert luca.active_for_authentication?

    assert_no_difference("User.count") do
      post admin_users_path, params: { user: { first_name: "", last_name: "X", email: "luca.bianchi@esempio.it",
                                               password: "corta", password_confirmation: "corta" } }
    end
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: "Nome: campo obbligatorio"
    assert_select ".avviso-ritardo li", text: "Email: già in uso"
    assert_select ".riga-appartenenza", count: 2, message: "le righe delle organizzazioni restano"
  end

  test "un'organizzazione nuova solo fra quelle non eliminate; nessuno si toglie da solo il ruolo di admin" do
    @san_michele.soft_delete!
    patch admin_user_path(users(:esterna)), params: { user: { first_name: "Giulia",
      memberships_attributes: { "0" => { organization_id: @san_michele.id, member: "1", role: "editor" } } } }
    assert_nil users(:esterna).reload.role_in(@san_michele)
    assert_equal [ @creola.name ], membership_rows(users(:esterna))

    get edit_admin_user_path(users(:michele))
    assert_select "input[type=checkbox][name='user[admin]'][disabled]"
    patch admin_user_path(users(:michele)), params: { user: { first_name: "Michele", admin: "0" } }
    assert users(:michele).reload.admin?

    patch admin_user_path(users(:maestra)), params: { user: { first_name: "Anna", admin: "1" } }
    assert users(:maestra).reload.admin?
  end

  test "nel menu dell'utente: le sue organizzazioni con il logo, poi per gli admin «Utenti», «Organizzazioni», «Checklist», e per tutti «Privacy», «Il mio account», «Esci»" do
    Membership.create!(user: users(:michele), organization: @san_michele, role: "editor")
    get organizations_path
    assert_select ".menu-utente-titolo", count: 0
    assert_select ".menu-utente a[href=?][title=?] .menu-utente-testo", organization_path(@san_michele), @san_michele.name,
                  text: @san_michele.name, message: "porta alla scheda dell'organizzazione"
    assert_select ".menu-utente a[href=?]", organization_path(@creola), count: 0, message: "solo quelle di cui è membro"
    assert_equal [ @san_michele.name, "Utenti", "Organizzazioni", "Checklist", "Privacy", "Il mio account", "Esci" ],
                 css_select(".menu-utente-voci .menu-utente-voce").map { |voce| (voce.at(".menu-utente-testo") || voce).text.strip }
    assert_select ".menu-utente a[href=?]", admin_users_path, text: "Utenti"
    assert_select ".menu-utente a[href=?]", user_path(users(:michele)), text: "Il mio account"
    assert_select ".menu-utente button", text: "Esci"
    assert_select ".link-pagine > a[href=?]", organizations_path, count: 0, message: "nella barra non c'è più"
    assert_select ".menu-utente-organizzazione .menu-utente-iniziali", text: "SS", message: "senza logo, le iniziali"

    @san_michele.icon.attach(io: file_fixture("sample.jpg").open, filename: "logo.jpg", content_type: "image/jpeg")
    get organizations_path
    assert_select ".menu-utente-organizzazione img.menu-utente-logo"
  end

  test "logo e nome dell'app portano ai post dell'organizzazione corrente, altrimenti all'elenco (admin) o alla pagina iniziale" do
    get organization_music_tracks_path(@creola)
    assert_select "a.marchio[href=?]", organization_posts_path(@creola)
    get user_path(users(:michele))
    assert_select "a.marchio[href=?]", organizations_path

    sign_out :user
    sign_in users(:ospite)
    get organization_posts_path(@creola)
    assert_select "a.marchio[href=?]", organization_posts_path(@creola)
    assert_select ".menu-utente a", text: "Checklist", count: 0, message: "la checklist è solo per gli admin"
    get user_path(users(:ospite))
    assert_select "a.marchio[href=?]", root_path, message: "chi non è admin non ha l'elenco: la pagina iniziale porta ai suoi post"
  end
end
