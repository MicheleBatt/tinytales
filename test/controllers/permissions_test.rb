require "test_helper"

# Chi può entrare, vedere e fare cosa (Ability, cancancan): admin, editor e ospiti delle organizzazioni.
class PermissionsTest < ActionDispatch::IntegrationTest
  setup do
    sign_out :user
    @creola = organizations(:creola)
    @san_michele = organizations(:san_michele)
  end

  def login(user)
    post user_session_path, params: { user: { email: user.email, password: "password-di-prova" } }
  end

  test "entra solo chi è admin o membro di almeno un'organizzazione (non eliminata)" do
    login users(:esterna)
    assert_redirected_to new_user_session_path
    follow_redirect!
    assert_select ".avviso", text: /non fa ancora parte di nessuna organizzazione/
    get organizations_path
    assert_redirected_to new_user_session_path

    login users(:ospite)
    assert_redirected_to organizations_path, "torna alla pagina che aveva chiesto prima di entrare"

    sign_out :user
    @creola.soft_delete!
    login users(:ospite)
    assert_redirected_to new_user_session_path, "solo organizzazioni eliminate: fuori"
    follow_redirect!
    assert_select ".avviso", text: /non fa ancora parte di nessuna organizzazione/
  end

  test "chi perde l'ultima appartenenza esce alla richiesta successiva" do
    login users(:ospite)
    get organization_posts_path(@creola)
    assert_response :success
    memberships(:paolo_creola).destroy!
    get organization_posts_path(@creola)
    assert_redirected_to new_user_session_path
  end

  test "dopo l'accesso: i post della prima organizzazione dell'utente, altrimenti l'elenco" do
    login users(:maestra)
    follow_redirect!
    assert_redirected_to organization_posts_path(@creola)

    sign_out :user
    login users(:michele)
    follow_redirect!
    assert_redirected_to organizations_path, "l'admin senza appartenenze va all'elenco"

    Membership.create!(user: users(:michele), organization: @san_michele, role: "editor")
    get root_path
    assert_redirected_to organization_posts_path(@san_michele)
  end

  test "chi non è admin vede solo le sue organizzazioni, non l'elenco di tutte né le altre; l'admin vede tutto" do
    login users(:ospite)
    get organization_path(@creola)
    assert_response :success
    assert_select ".briciole a[href=?]", organizations_path, count: 0
    assert_select ".menu-utente a[href=?]", organizations_path, count: 0
    assert_select ".menu-utente a[href=?]", organization_path(@creola)
    assert_select ".menu-utente a[href=?]", organization_path(@san_michele), count: 0
    get organizations_path
    assert_response :not_found, "l'elenco di tutte le organizzazioni per lui non esiste"
    get new_organization_path
    assert_response :not_found
    get organization_path(@san_michele)
    assert_response :not_found
    get organization_posts_path(@san_michele)
    assert_response :not_found
    get organization_post_path(@san_michele, posts(:recita_san_michele))
    assert_response :not_found

    sign_out :user
    login users(:michele)
    get organizations_path
    assert_select ".riga-organizzazione", count: 2
  end

  test "un ospite vede tutto ma non crea, non modifica e non usa Claude" do
    login users(:ospite)
    get organization_posts_path(@creola)
    assert_response :success
    assert_select "a[href=?]", new_organization_post_path(@creola), count: 0
    assert_select "[data-action='post-suggestions#open']", count: 0
    get organization_post_path(@creola, posts(:mensa))
    assert_response :success
    assert_select "a[href=?]", edit_organization_post_path(@creola, posts(:mensa)), count: 0
    assert_select ".azioni-post form", count: 0, message: "niente pubblica, programma, spubblica, elimina"
    assert_select ".azioni-post .bottone", count: 1, text: "⤓ Esporta PDF", message: "solo «Esporta PDF», che è in sola lettura"
    get organization_music_tracks_path(@creola)
    assert_response :success
    assert_select "a[href=?]", new_organization_music_track_path(@creola), count: 0
    get organization_path(@creola)
    assert_select ".membri li", count: 2, message: "l'ospite vede i membri"
    assert_select ".membri a", count: 0, message: "ma non li aggiunge né li modifica"
    assert_select ".membri form", count: 0, message: "e non li rimuove"
    get new_organization_membership_path(@creola)
    assert_response :forbidden

    get new_organization_post_path(@creola)
    assert_response :forbidden
    assert_select "h1", "Accesso non consentito"
    assert_select ".codice", "Errore 403"
    assert_no_difference("Post.count") { post organization_posts_path(@creola), params: { post: { title: "Da ospite" } } }
    assert_redirected_to root_path, "un modulo che non si può inviare riporta alla pagina iniziale con l'avviso"
    assert_equal "Non hai i permessi per questa operazione.", flash[:alert]
    patch organization_post_path(@creola, posts(:mensa)), params: { post: { title: "Cambiato" } }
    assert_no_difference("Post.count") { delete organization_post_path(@creola, posts(:mensa)) }
    patch publish_organization_post_path(@creola, posts(:mensa))
    assert_not_equal "Cambiato", posts(:mensa).reload.title
    assert posts(:mensa).draft?
    get new_organization_music_track_path(@creola)
    assert_response :forbidden

    post organization_assistant_messages_path(@creola), params: { message: "ciao", token: SecureRandom.uuid }, as: :json
    assert_response :forbidden
    post organization_post_suggestions_path(@creola), params: { token: SecureRandom.uuid }, headers: { "Accept" => "application/x-ndjson" }
    assert_response :forbidden
    assert_no_difference("Membership.count") do
      post organization_memberships_path(@creola), params: { membership: { email: users(:esterna).email, role: "guest" } }
    end
  end

  test "un editor crea contenuti, gestisce i membri (non se stesso) e la sua organizzazione, ma non crea né elimina organizzazioni" do
    login users(:maestra)
    get organization_posts_path(@creola)
    assert_select "a[href=?]", new_organization_post_path(@creola)
    assert_difference("@creola.posts.count") { post organization_posts_path(@creola), params: { post: { title: "Da editor" } } }
    assert_equal users(:maestra), Post.order(:id).last.user

    get organization_path(@creola)
    assert_select ".membri a[href=?]", new_organization_membership_path(@creola), text: "Aggiungi un membro"
    assert_select "##{dom_id(memberships(:paolo_creola))} a[href=?]", edit_organization_membership_path(@creola, memberships(:paolo_creola))
    assert_select "##{dom_id(memberships(:paolo_creola))} form[action=?][data-turbo-confirm] button", organization_membership_path(@creola, memberships(:paolo_creola)),
                  text: "Rimuovi", message: "si rimuove dalla scheda, dopo la conferma"
    assert_select "##{dom_id(memberships(:paolo_creola))} form[data-turbo-confirm*=?]", "Paolo"
    assert_select "##{dom_id(memberships(:anna_creola))} a", count: 0, message: "non può modificare se stessa"
    assert_select "##{dom_id(memberships(:anna_creola))} form", count: 0, message: "né rimuoversi"
    get new_organization_membership_path(@creola)
    assert_response :success
    assert_select "input[type=email][name='membership[email]']"
    assert_select "input[type=radio][name='membership[role]'][value=guest][checked]"

    assert_difference("@creola.memberships.count") do
      post organization_memberships_path(@creola), params: { membership: { email: " Giulia.Neri@esempio.it ", role: "editor" } }
    end
    assert_redirected_to organization_path(@creola, anchor: "membri")
    assert_equal "editor", users(:esterna).role_in(@creola.reload)
    post organization_memberships_path(@creola), params: { membership: { email: "nessuno@esempio.it", role: "guest" } }
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: /Nessun utente con l'email «nessuno@esempio.it»/
    assert_select "input[name='membership[email]'][value=?]", "nessuno@esempio.it"
    post organization_memberships_path(@creola), params: { membership: { email: users(:ospite).email, role: "guest" } }
    assert_select ".avviso-ritardo li", text: /fa già parte/

    get edit_organization_membership_path(@creola, memberships(:paolo_creola))
    assert_response :success
    assert_select "button", text: /Togli|Rimuovi/, count: 0, message: "nella modifica solo il ruolo: si rimuove dalla scheda"
    patch organization_membership_path(@creola, memberships(:paolo_creola)), params: { membership: { role: "editor" } }
    assert_redirected_to organization_path(@creola, anchor: "membri")
    assert memberships(:paolo_creola).reload.editor?
    patch organization_membership_path(@creola, memberships(:paolo_creola)), params: { membership: { role: "capo" } }
    assert_response :unprocessable_content

    get edit_organization_membership_path(@creola, memberships(:anna_creola))
    assert_response :forbidden, "non cambia il proprio ruolo"
    patch organization_membership_path(@creola, memberships(:anna_creola)), params: { membership: { role: "guest" } }
    assert memberships(:anna_creola).reload.editor?

    assert_difference("@creola.memberships.count", -1) { delete organization_membership_path(@creola, memberships(:paolo_creola)) }
    assert_no_difference("Membership.count") { delete organization_membership_path(@creola, memberships(:anna_creola)) }
    assert_redirected_to root_path

    get new_organization_path
    assert_response :not_found
    assert_no_difference("Organization.count") { post organizations_path, params: { organization: { name: "Nuova" } } }
    assert_response :not_found
    get organizations_path
    assert_response :not_found
    delete organization_path(@creola)
    assert_redirected_to root_path
    assert_not @creola.reload.deleted?, "eliminare un'organizzazione è solo dell'admin"

    # Lettura e scrittura sulla sua organizzazione: ne modifica le impostazioni.
    get edit_organization_path(@creola)
    assert_response :success
    patch organization_path(@creola), params: { organization: { name: @creola.name, phone: "049 111 2222" } }
    assert_redirected_to organization_path(@creola)
    assert_equal "049 111 2222", @creola.reload.phone
    get organization_path(@creola)
    assert_select "a[href=?]", edit_organization_path(@creola), text: "Modifica"
    assert_select "[data-action='context-analysis#open']"
    assert_select "button", text: "Elimina", count: 0
  end

  test "un ospite non modifica le impostazioni dell'organizzazione e non lancia l'analisi" do
    login users(:ospite)
    get organization_path(@creola)
    assert_select "a[href=?]", edit_organization_path(@creola), count: 0
    assert_select "[data-action='context-analysis#open']", count: 0
    get edit_organization_path(@creola)
    assert_response :forbidden
    patch organization_path(@creola), params: { organization: { name: "Presa" } }
    assert_equal "Scuola dell'Infanzia Santa Maria Goretti", @creola.reload.name
    post organization_analysis_path(@creola), headers: { "Accept" => "application/x-ndjson" }
    assert_response :forbidden
  end

  test "un editor di un'organizzazione è solo ospite, o estraneo, nelle altre" do
    Membership.create!(user: users(:maestra), organization: @san_michele, role: "guest")
    login users(:maestra)
    get organization_posts_path(@san_michele)
    assert_response :success
    assert_select "a[href=?]", new_organization_post_path(@san_michele), count: 0
    get new_organization_post_path(@san_michele)
    assert_response :forbidden
    assert_no_difference("Membership.count") do
      post organization_memberships_path(@san_michele), params: { membership: { email: users(:esterna).email, role: "guest" } }
    end
  end

  test "un ospite scarica il report PDF dei post della sua organizzazione" do
    PostsReport.printer = ->(_html, pdf) { File.write(pdf, "%PDF-1.4 finto") }
    PostsReport.text_of = ->(_pdf) { [] }
    login users(:ospite)
    get report_organization_posts_path(@creola)
    assert_response :success
    assert_equal "application/pdf", response.media_type
    get report_organization_posts_path(@san_michele)
    assert_response :not_found
  ensure
    PostsReport.printer = nil
    PostsReport.text_of = nil
  end

  test "l'admin lavora anche nelle organizzazioni di cui non è membro: contenuti, impostazioni, membri" do
    login users(:michele)
    assert_nil users(:michele).role_in(@san_michele)
    get organization_posts_path(@san_michele)
    assert_select "a[href=?]", new_organization_post_path(@san_michele)
    assert_select "[data-action='post-suggestions#open']"
    assert_difference("@san_michele.posts.count") { post organization_posts_path(@san_michele), params: { post: { title: "Dall'admin" } } }
    get new_organization_music_track_path(@san_michele)
    assert_response :success
    patch organization_post_path(@san_michele, posts(:recita_san_michele)), params: { post: { title: "Recita (admin)" } }
    assert_equal "Recita (admin)", posts(:recita_san_michele).reload.title
    get edit_organization_path(@san_michele)
    assert_response :success
    get new_organization_membership_path(@san_michele)
    assert_response :success
    get edit_organization_membership_path(@creola, memberships(:anna_creola))
    assert_response :success
  end

  test "l'admin fa tutto: crea ed elimina organizzazioni, gestisce i membri ovunque" do
    login users(:michele)
    get organizations_path
    assert_select "a[href=?]", new_organization_path
    assert_difference("Organization.count") { post organizations_path, params: { organization: { name: "Scuola Primaria di Saccolongo" } } }
    assert_difference("Membership.count") do
      post organization_memberships_path(@san_michele), params: { membership: { email: users(:esterna).email, role: "editor" } }
    end
    assert_difference("Membership.count", -1) { delete organization_membership_path(@creola, memberships(:anna_creola)) }
    delete organization_path(@san_michele)
    assert @san_michele.reload.deleted?
  end
end
