require "test_helper"

class OrganizationTest < ActiveSupport::TestCase
  test "il nome è obbligatorio e unico, senza distinguere maiuscole e spazi" do
    assert_not Organization.new(name: "  ").valid?

    copy = Organization.new(name: "  scuola san michele   ARCANGELO ")
    assert_not copy.valid?
    assert_includes copy.errors[:name], "già in uso"
    assert_equal "scuola san michele ARCANGELO", copy.name

    assert Organization.new(name: "Scuola Primaria di Saccolongo").valid?
  end

  test "email e telefono sono facoltativi, ma se ci sono devono essere validi" do
    organization = Organization.new(name: "Nuova", email: " Segreteria@Esempio.IT ", phone: "049 123 4567")
    assert organization.valid?
    assert_equal "segreteria@esempio.it", organization.email

    organization.email = "non-una-email"
    organization.phone = "chiamateci"
    assert_not organization.valid?
    assert organization.errors.include?(:email)
    assert organization.errors.include?(:phone)

    organization.email = ""
    organization.phone = " "
    assert organization.valid?
    assert_nil organization.email
    assert_nil organization.phone
  end

  test "il logo dev'essere un'immagine" do
    organization = organizations(:san_michele)
    organization.logo.attach(io: StringIO.new("<svg onload='alert(1)'/>"), filename: "logo.svg", content_type: "image/svg+xml")
    assert_not organization.valid?
    assert organization.errors.include?(:logo)

    organization.logo.attach(io: file_fixture("sample.jpg").open, filename: "logo.jpg", content_type: "image/jpeg")
    assert organization.valid?
  end

  test "un social è abilitato alla pubblicazione quando la sua pagina ha le credenziali" do
    creola = organizations(:creola)
    assert_equal [ social_pages(:facebook) ], creola.publishing_pages
    assert_equal social_pages(:instagram), creola.social_page(:instagram)
    assert_not social_pages(:instagram).connected?
    assert_nil organizations(:san_michele).social_page(:instagram)
  end

  test "ogni organizzazione ha al più una pagina per social" do
    page = organizations(:creola).social_pages.new(platform: "facebook", name: "Doppione", url: "https://www.facebook.com/doppione/")
    assert_not page.valid?
    assert page.errors.include?(:platform)

    assert organizations(:san_michele).social_pages.new(platform: "instagram", name: "sanmichele",
                                                        url: "https://www.instagram.com/sanmichele/").valid?
  end

  test "il token della pagina è cifrato nel database" do
    raw = SocialPage.connection.select_value("SELECT access_token FROM social_pages WHERE id = #{social_pages(:san_michele_facebook).id}")
    assert_not_includes raw, "token-san-michele"
    assert_equal "token-san-michele", social_pages(:san_michele_facebook).reload.access_token
  end

  test "un post esce solo sulle pagine della sua organizzazione" do
    publication = Publication.new(post: posts(:mensa), social_page: social_pages(:san_michele_facebook))
    assert_not publication.valid?
    assert publication.errors.include?(:social_page)
  end

  test "dal terminale l'organizzazione si indica per id o per nome; se ce n'è una sola si può omettere" do
    assert_equal organizations(:san_michele), Organization.lookup!(organizations(:san_michele).id.to_s)
    assert_equal organizations(:creola), Organization.lookup!("scuola dell'infanzia santa maria goretti")
    assert_raises(ActiveRecord::RecordNotFound) { Organization.lookup!(nil) }
    assert_raises(ActiveRecord::RecordNotFound) { Organization.lookup!("Scuola inesistente") }

    organizations(:san_michele).posts.destroy_all
    SocialPage.where(organization: organizations(:san_michele)).delete_all
    organizations(:san_michele).reload.destroy!
    assert_equal organizations(:creola), Organization.lookup!(nil)
  end

  test "un'organizzazione con post o pagine social non si cancella" do
    assert_not organizations(:creola).destroy
    assert Organization.exists?(organizations(:creola).id)
  end
end
