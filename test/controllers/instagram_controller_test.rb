require "test_helper"

# Le pagine dell'app con Instagram: programmazione fatta dall'app, pubblicazioni mancate e «Pubblica ora su Instagram».
class InstagramControllerTest < ActionDispatch::IntegrationTest
  setup do
    @creola = organizations(:creola)
    @instagram = social_pages(:instagram)
    @instagram.update!(external_id: "1784", access_token: "token-di-prova")
  end

  def make(pages:, publish_at: 2.days.from_now)
    post = @creola.posts.create!(title: "Festa", body: "Ciao", user: users(:michele), publish_at:, social_pages: pages)
    post.media.attach(io: file_fixture("sample.jpg").open, filename: "festa.jpg", content_type: "image/jpeg")
    post.reload
  end

  test "un post nuovo propone già tutte le pagine collegate, anche Instagram" do
    get new_organization_post_path(@creola)
    assert_select "input[type=checkbox][value=?][checked]", @instagram.id.to_s
  end

  test "programmare su Instagram: la finestra non ha i limiti di Facebook e l'avviso dice di tenere accesa l'app" do
    post = make(pages: [ @instagram ])
    get organization_post_path(@creola, post)
    assert_select "form[data-confirm-datetime-window=app]"
    assert_select "form[data-confirm-datetime-help*=?]", "Su Instagram lo pubblica l'app"

    patch schedule_organization_post_path(@creola, post)
    assert post.reload.scheduled?
    assert_match "Su Instagram lo pubblica l'app: a quell'ora tienila accesa.", flash[:notice]
    assert_empty @facebook.calls

    get organization_post_path(@creola, post)
    assert_select ".sui-social-stato", /all'ora stabilita lo pubblica l'app/
  end

  test "un post uscito su Facebook ma non su Instagram: avviso, segno nell'elenco e «Pubblica ora su Instagram»" do
    post = make(pages: [ social_pages(:facebook), @instagram ])
    post.update_columns(status: "published", publish_at: 1.hour.ago)
    post.publications.find_by!(social_page: social_pages(:facebook)).update!(remote_id: "1234_5", remote_kind: "feed")
    post.publications.find_by!(social_page: @instagram).update!(missed_at: 50.minutes.ago, sync_error: "Non è uscito: l'app era spenta.")

    get organization_post_path(@creola, post)
    assert_select ".avviso-ritardo", /su Instagram non è uscito/
    assert_select "button", "Pubblica ora su Instagram"
    get organization_posts_path(@creola)
    assert_select ".pill-late", "Non uscito su Instagram"

    patch publish_missed_organization_post_path(@creola, post)
    assert_equal "Post pubblicato adesso anche su Instagram.", flash[:notice]
    assert post.publications.find_by!(social_page: @instagram).on_social?
  end
end
