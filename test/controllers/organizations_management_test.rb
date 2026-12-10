require "test_helper"

# Elenco, scheda, creazione, modifica ed eliminazione (logica) delle organizzazioni,
# con l'abilitazione delle pagine social su cui l'app pubblica.
class OrganizationsManagementTest < ActionDispatch::IntegrationTest
  setup do
    @creola = organizations(:creola)
    @san_michele = organizations(:san_michele)
  end

  def facebook_fields(overrides = {})
    { platform: "facebook", enabled: "1", name: "Scuola Primaria di Saccolongo",
      url: "https://www.facebook.com/primariasaccolongo/", external_id: "9999", access_token: "token-saccolongo" }.merge(overrides)
  end

  test "l'elenco mostra le organizzazioni attive, con i social abilitati e il numero di post" do
    @san_michele.soft_delete!
    get organizations_path
    assert_response :success
    assert_select ".riga-organizzazione", count: 1
    assert_select "##{dom_id(@creola)} a.riga-titolo[href=?]", organization_path(@creola), text: @creola.name
    assert_select "##{dom_id(@creola)} .pill-published", text: "Facebook", count: 1 # Instagram non ha credenziali
    assert_select "##{dom_id(@creola)} .data-mono", text: @creola.posts.count.to_s
    assert_no_match @san_michele.name, response.body
  end

  test "la scheda mostra contatti, pagine social con il loro stato e contenuti, senza mai il token" do
    get organization_path(@creola)
    assert_response :success
    assert_select "h1", text: @creola.name
    assert_select "a[href=?]", "mailto:smgoretti@alice.it"
    assert_select "a[href=?]", "tel:+393346250626"
    assert_select ".elenco-social li", count: 2
    assert_select ".elenco-social li", text: /Facebook.*abilitata/m
    assert_select ".elenco-social li", text: /Instagram.*non abilitata/m
    assert_select ".marchio-sotto", text: @creola.name
    assert_no_match "token-di-prova", response.body
  end

  test "nel form c'è la sezione Facebook; il token salvato non viene mai mostrato" do
    get new_organization_path
    assert_response :success
    assert_select "fieldset#pagina-facebook input[name=?]", "organization[social_pages_attributes][0][access_token]"
    assert_select "fieldset#pagina-instagram input[name=?]", "organization[social_pages_attributes][1][external_id]"
    assert_select "fieldset#pagina-instagram", text: /attraverso la pagina Facebook/

    get edit_organization_path(@creola)
    assert_response :success
    assert_select "fieldset#pagina-facebook input[type=checkbox][name*=enabled][checked]"
    assert_select "fieldset#pagina-facebook input[type=password][placeholder*=salvato]:not([value])"
    assert_no_match "token-di-prova", response.body
  end

  test "crea un'organizzazione con la sua pagina Facebook abilitata, token cifrato" do
    assert_difference [ "Organization.count", "SocialPage.count" ], 1 do
      post organizations_path, params: { organization: {
        name: "  Scuola Primaria di Saccolongo ", email: "Info@Saccolongo.IT", phone: "049 801 0000",
        logo: Rack::Test::UploadedFile.new(file_fixture("sample.jpg"), "image/jpeg"),
        social_pages_attributes: { "0" => facebook_fields }
      } }
    end
    created = Organization.order(:id).last
    assert_redirected_to organization_path(created)
    assert_equal "Scuola Primaria di Saccolongo", created.name
    assert_equal "info@saccolongo.it", created.email
    assert created.logo.attached?
    assert_not created.deleted?

    page = created.social_page(:facebook)
    assert page.connected?
    assert_equal "token-saccolongo", page.access_token
    raw = SocialPage.connection.select_value("SELECT access_token FROM social_pages WHERE id = #{page.id}")
    assert_not_includes raw, "token-saccolongo"

    follow_redirect!
    assert_select ".avviso-ok", text: /creata/
  end

  test "una sezione social lasciata vuota non crea la pagina" do
    assert_difference("Organization.count") do
      assert_no_difference("SocialPage.count") do
        post organizations_path, params: { organization: {
          name: "Asilo nido Girotondo",
          social_pages_attributes: { "0" => { platform: "facebook", enabled: "0", name: "", url: "", external_id: "", access_token: "" } }
        } }
      end
    end
    assert_empty Organization.order(:id).last.social_pages
  end

  test "abilitare una pagina richiede id e token" do
    assert_no_difference [ "Organization.count", "SocialPage.count" ] do
      post organizations_path, params: { organization: {
        name: "Asilo nido Girotondo",
        social_pages_attributes: { "0" => facebook_fields(external_id: "", access_token: "") }
      } }
    end
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: /ID della pagina/
    assert_select ".avviso-ritardo li", text: /token/i
  end

  test "creando un'organizzazione con il nome di un'eliminata si recupera quella, con i dati nuovi e i suoi post" do
    posts_before = @san_michele.posts.count
    @san_michele.soft_delete!

    assert_no_difference [ "Organization.count", "SocialPage.count" ] do
      post organizations_path, params: { organization: {
        name: "scuola san michele ARCANGELO", email: "segreteria@sanmichele.it", phone: "",
        social_pages_attributes: { "0" => facebook_fields(name: "San Michele", url: "https://www.facebook.com/sanmichele.nuova/",
                                                           external_id: "5678", access_token: "") }
      } }
    end
    @san_michele.reload
    assert_redirected_to organization_path(@san_michele)
    assert_not @san_michele.deleted?
    assert_equal "scuola san michele ARCANGELO", @san_michele.name
    assert_equal "segreteria@sanmichele.it", @san_michele.email
    assert_equal posts_before, @san_michele.posts.count
    page = social_pages(:san_michele_facebook).reload
    assert_equal "https://www.facebook.com/sanmichele.nuova/", page.url
    assert_equal "token-san-michele", page.access_token, "token lasciato vuoto: resta quello salvato"

    follow_redirect!
    assert_select ".avviso-ok", text: /era stata eliminata/
  end

  test "il nome di un'organizzazione attiva non si può riusare" do
    assert_no_difference("Organization.count") do
      post organizations_path, params: { organization: { name: @creola.name.upcase } }
    end
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: "Nome: già in uso"
  end

  test "la modifica aggiorna i dati; il token vuoto non cambia, disabilitare lo cancella e lascia la pagina" do
    page = social_pages(:facebook)
    patch organization_path(@creola), params: { organization: {
      name: @creola.name, phone: "+39 049 555 1234",
      social_pages_attributes: { "0" => { id: page.id, platform: "facebook", enabled: "1", name: page.name, url: page.url,
                                          external_id: page.external_id, access_token: "" } }
    } }
    assert_redirected_to organization_path(@creola)
    assert_equal "+39 049 555 1234", @creola.reload.phone
    assert_equal "token-di-prova", page.reload.access_token

    patch organization_path(@creola), params: { organization: {
      name: @creola.name,
      social_pages_attributes: { "0" => { id: page.id, platform: "facebook", enabled: "0", name: page.name, url: page.url,
                                          external_id: page.external_id, access_token: "" } }
    } }
    assert_redirected_to organization_path(@creola)
    page.reload
    assert_nil page.access_token
    assert_not page.connected?
    assert_equal "1234", page.external_id
    assert_not_empty page.publications, "i post già usciti restano collegati alla pagina"

    get new_organization_post_path(@creola)
    assert_select "input[name='post[social_page_ids][]'][type=checkbox]", count: 0
  end

  test "dal form di un'organizzazione non si tocca la pagina social di un'altra" do
    other = social_pages(:san_michele_facebook)
    patch organization_path(@creola), params: { organization: {
      name: @creola.name,
      social_pages_attributes: { "0" => { id: other.id, platform: "facebook", enabled: "1", name: "Presa",
                                          url: "https://www.facebook.com/presa/", external_id: "1", access_token: "rubato" } }
    } }
    other.reload
    assert_equal "Scuola San Michele Arcangelo", other.name
    assert_equal "token-san-michele", other.access_token
    assert_equal @san_michele, other.organization
  end

  test "icona e logo: uno non valido non resta e va scelto di nuovo; si caricano e si rimuovono ognuno per conto suo" do
    svg = -> { Rack::Test::UploadedFile.new(StringIO.new("<svg/>"), "image/svg+xml", original_filename: "logo.svg") }
    jpg = -> { Rack::Test::UploadedFile.new(file_fixture("sample.jpg"), "image/jpeg") }
    patch organization_path(@creola), params: { organization: { name: @creola.name, logo: svg.call } }
    assert_response :unprocessable_content
    assert_select ".avviso-info", text: /Il logo scelto non è stato caricato/
    assert_not @creola.reload.logo.attached?

    patch organization_path(@creola), params: { organization: { name: @creola.name, icon: svg.call, logo: jpg.call } }
    assert_response :unprocessable_content
    assert_select ".avviso-info", text: /L'icona scelta e il logo scelto non sono stati caricati/

    get edit_organization_path(@creola)
    assert_select ".zona-file input[type=file][name='organization[icon]']"
    assert_select ".zona-file input[type=file][name='organization[logo]']"

    patch organization_path(@creola), params: { organization: { name: @creola.name, icon: jpg.call, logo: jpg.call, payoff: "  Crescere   insieme " } }
    @creola.reload
    assert @creola.icon.attached?
    assert @creola.logo.attached?
    assert_equal "Crescere insieme", @creola.payoff
    follow_redirect!
    assert_select ".pagina-payoff", text: "Crescere insieme"
    assert_select "img.logo-completo"

    perform_enqueued_jobs do
      patch organization_path(@creola), params: { organization: { name: @creola.name, remove_logo: "1" } }
    end
    assert_not @creola.reload.logo.attached?
    assert @creola.icon.attached?, "l'icona resta"
  end

  test "il contesto per Claude si imposta dal form e compare nella scheda" do
    base = Pathname(Dir.mktmpdir("contesti"))
    original = Organization.context_base
    Organization.context_base = base.to_s
    folder = base.join("san-michele").tap(&:mkpath)

    get edit_organization_path(@san_michele)
    assert_select "template input[name='organization[context_urls][]']", 1
    assert_select "input[type=hidden][name='organization[context_urls][]'][value='']", 1

    patch organization_path(@san_michele), params: { organization: { name: @san_michele.name, context_urls: [ "", "https://www.sanmichele.it/", "/etc" ] } }
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: /Contesto per Claude: «\/etc» dev'essere una cartella o un file dentro/
    assert_select ".elenco-indirizzi input[aria-invalid=true][value='/etc']", 1
    assert_select ".elenco-indirizzi input[aria-invalid=false][value='https://www.sanmichele.it/']", 1

    patch organization_path(@san_michele), params: { organization: { name: @san_michele.name,
                                                                      context_urls: [ "", "#{folder}/", "https://www.sanmichele.it/" ] } }
    assert_redirected_to organization_path(@san_michele)
    assert_equal [ folder.to_s, "https://www.sanmichele.it/" ], @san_michele.reload.context_urls
    follow_redirect!
    assert_select ".elenco-contesto code", text: folder.to_s
    assert_select ".elenco-contesto a[href=?]", "https://www.sanmichele.it/"

    FileUtils.rm_rf(folder)
    get organization_path(@san_michele)
    assert_select ".elenco-contesto .pill-late", text: "non trovato"

    patch organization_path(@san_michele), params: { organization: { name: @san_michele.name, context_urls: [ "" ] } }
    assert_equal [], @san_michele.reload.context_urls, "togliendo tutte le righe il contesto si svuota"
    follow_redirect!
    assert_select ".dati-organizzazione .vuoto", text: "non indicato"
  ensure
    Organization.context_base = original
    FileUtils.rm_rf(base) if base
  end

  test "le istruzioni per Claude si scrivono nel form e valgono solo per l'organizzazione" do
    get edit_organization_path(@creola)
    assert_select "textarea[name='organization[assistant_instructions]']", text: /martedì o giovedì/

    patch organization_path(@san_michele), params: { organization: { name: @san_michele.name,
                                                                     assistant_instructions: "  Pubblichiamo il venerdì.\n" } }
    assert_redirected_to organization_path(@san_michele)
    assert_equal "Pubblichiamo il venerdì.", @san_michele.reload.assistant_instructions
    assert_equal "Pubblichiamo di solito martedì o giovedì alle 20.30.", @creola.reload.assistant_instructions
    follow_redirect!
    assert_select ".dati-organizzazione dd", text: "24 caratteri per Claude"
  end

  test "descrizione breve e premessa del report si scrivono nel form" do
    patch organization_path(@san_michele), params: { organization: { name: @san_michele.name,
                                                                     description: "  Saccolongo   (PD) ",
                                                                     report_preface: "## Perché pubblichiamo\n\nPer farci conoscere." } }
    assert_redirected_to organization_path(@san_michele)
    @san_michele.reload
    assert_equal "Saccolongo (PD)", @san_michele.description
    assert_equal "## Perché pubblichiamo\n\nPer farci conoscere.", @san_michele.report_preface
    follow_redirect!
    assert_select ".pagina-sotto", text: "Saccolongo (PD)"

    get edit_organization_path(@san_michele)
    assert_select "textarea[name='organization[report_preface]']", text: /Perché pubblichiamo/
  end

  test "rinominare con il nome di un'eliminata spiega come recuperarla" do
    @san_michele.soft_delete!
    patch organization_path(@creola), params: { organization: { name: @san_michele.name } }
    assert_response :unprocessable_content
    assert_select ".avviso-ritardo li", text: /organizzazione eliminata/
  end

  test "eliminare è logico: l'organizzazione sparisce dall'app ma i suoi dati restano" do
    posts_count = @san_michele.posts.count
    assert_no_difference [ "Organization.count", "Post.count", "SocialPage.count" ] do
      delete organization_path(@san_michele)
    end
    assert_redirected_to organizations_path
    assert @san_michele.reload.deleted?
    assert_equal posts_count, @san_michele.posts.count

    get organization_path(@san_michele)
    assert_response :not_found
    get edit_organization_path(@san_michele)
    assert_response :not_found
    get organization_posts_path(@san_michele)
    assert_response :not_found
    delete organization_path(@san_michele)
    assert_response :not_found
  end
end
