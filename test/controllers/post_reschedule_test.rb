require "test_helper"

# Il trascinamento nel calendario: bozze e programmati cambiano giorno (non ora), da oggi in poi, anche sui social.
class PostRescheduleTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Time.zone.parse("2026-11-10 12:00")
    @creola = organizations(:creola)
    @back = "/organizzazioni/#{@creola.id}/posts?vista=calendario&mese=2026-11"
  end
  teardown { travel_back }

  def move(post, day) = patch(reschedule_organization_post_path(@creola, post), params: { giorno: day, return_to: @back })

  def assert_refused(message)
    assert_redirected_to @back
    follow_redirect!
    assert_select "dialog.errore-popup h2", "Spostamento non riuscito"
    assert_select "dialog.errore-popup .conferma-messaggio", message
  end

  test "nel calendario si trascinano bozze e programmati, e si rilascia da oggi in poi" do
    get @back
    assert_select ".calendario[data-controller='post-preview calendar-move']"
    assert_select "a.evento-draft[draggable=true][data-move-url='#{reschedule_organization_post_path(@creola, posts(:mensa))}']:not([data-move-busy])"
    assert_select "a.evento-scheduled[draggable=true][data-move-busy='Spostamento del post sulla pagina Facebook in corso…']"
    assert_select "a.evento-published[draggable=false]:not([data-move-url])"
    assert_select ".giorno[data-giorno='2026-11-09']:not([data-accetta])"
    assert_select ".giorno[data-giorno='2026-11-10'][data-accetta]"
    assert_select ".giorno[data-giorno='2026-11-11'][data-accetta]"
  end

  test "una bozza cambia giorno e tiene l'ora, senza toccare i social" do
    move posts(:mensa), "2026-11-20"
    assert_redirected_to @back
    assert_equal Time.zone.parse("2026-11-20 20:30"), posts(:mensa).reload.publish_at
    assert posts(:mensa).draft?
    assert_empty @facebook.calls
  end

  test "l'ora resta la stessa anche a cavallo del cambio dell'ora legale" do
    move posts(:mensa), "2027-04-02"
    assert_equal "2027-04-02 20:30", posts(:mensa).reload.publish_at.in_time_zone.strftime("%F %H:%M")
  end

  test "un programmato si sposta anche su Facebook: prima il nuovo, poi via il vecchio" do
    move posts(:promemoria), "2026-11-25"
    assert_redirected_to @back
    assert_equal Time.zone.parse("2026-11-25 20:30"), posts(:promemoria).reload.publish_at
    assert posts(:promemoria).scheduled?
    feed = @facebook.calls.find { |c| c.path == "1234/feed" }
    assert_equal Time.zone.parse("2026-11-25 20:30").to_i, feed.params[:scheduled_publish_time]
    assert_equal [ "1234_888" ], @facebook.paths(:delete)
    assert_not_equal "1234_888", publications(:promemoria_facebook).reload.remote_id
    follow_redirect!
    assert_select ".avviso-ok", /spostato a mercoledì 25 novembre 2026, ore 20.30, anche sui social/
  end

  test "se Facebook rifiuta, il programmato resta alla data di prima, qui e lì" do
    @facebook.fail_on(:post, %r{/feed\z}, "Token scaduto")
    move posts(:promemoria), "2026-11-25"
    assert_equal Time.zone.parse("2026-11-18 20:30"), posts(:promemoria).reload.publish_at
    assert posts(:promemoria).scheduled?
    assert_equal "1234_888", publications(:promemoria_facebook).reload.remote_id
    assert_empty @facebook.paths(:delete)
    assert_refused(/Promemoria Open Day.*Token scaduto.*La data resta quella di prima/m)
  end

  test "un programmato non va oltre i 30 giorni che accetta Facebook" do
    move posts(:promemoria), "2026-12-20"
    assert_equal Time.zone.parse("2026-11-18 20:30"), posts(:promemoria).reload.publish_at
    assert_empty @facebook.calls
    assert_refused(/30 giorni/)
  end

  test "un errore imprevisto non lascia nell'app una data diversa da quella di Facebook" do
    @facebook.define_singleton_method(:post) { |*, **| raise "imprevisto" }
    assert_raises(RuntimeError) { PostSync.new(posts(:promemoria)).reschedule!(Time.zone.parse("2026-11-25 20:30")) }
    assert_equal Time.zone.parse("2026-11-18 20:30"), posts(:promemoria).reload.publish_at
  end

  test "oggi va bene; un programmato con l'ora già passata no, una bozza sì ma con l'avviso" do
    move posts(:promemoria), "2026-11-10"
    assert_equal Time.zone.parse("2026-11-10 20:30"), posts(:promemoria).reload.publish_at

    posts(:promemoria).update_column(:publish_at, Time.zone.parse("2026-11-18 08:00"))
    move posts(:promemoria), "2026-11-10"
    assert_equal 18, posts(:promemoria).reload.publish_at.day
    assert_refused(/\(08.00\) oggi è già passata/)

    posts(:mensa).update_column(:publish_at, Time.zone.parse("2026-11-12 08:00"))
    move posts(:mensa), "2026-11-10"
    assert_equal 10, posts(:mensa).reload.publish_at.day
    follow_redirect!
    assert_select ".avviso-ok", /Quell'ora però è già passata/
  end

  test "niente giorni passati, date non valide, pubblicati o importati" do
    move posts(:mensa), "2026-11-09"
    assert_refused(/giorno passato/)
    move posts(:mensa), "boh"
    assert_refused(/non è valido/)
    assert_equal 12, posts(:mensa).reload.publish_at.day

    assert_no_changes -> { posts(:open_day).reload.publish_at } do
      move posts(:open_day), "2026-11-20"
      posts(:open_day).update_column(:origin, "facebook")
      move posts(:open_day), "2026-11-20"
    end
    assert_empty @facebook.calls
  end

  test "una bozza senza data si trascina su un giorno e prende l'ora predefinita" do
    get @back
    assert_select ".calendario-senza-data a.evento[draggable=true][data-move-url='#{reschedule_organization_post_path(@creola, posts(:festa_di_natale))}']"
    move posts(:festa_di_natale), "2026-11-20"
    assert_equal Time.zone.parse("2026-11-20 18:30"), posts(:festa_di_natale).reload.publish_at
    assert posts(:festa_di_natale).draft?
    assert_empty @facebook.calls
    follow_redirect!
    assert_select ".avviso-ok", /ore 18.30\. L'ora è quella predefinita/
    assert_select ".calendario-senza-data", 0
    assert_select ".giorno[data-giorno='2026-11-20'] a.evento", /Festa di Natale/
  end

  test "una storia programmata, che pubblica l'app, si sposta senza chiamare i social" do
    story = @creola.posts.create!(kind: "story", title: "Storia", user: users(:michele), publish_at: 3.days.from_now, social_pages: [ social_pages(:facebook) ])
    story.media.attach(io: file_fixture("sample.jpg").open, filename: "a.jpg", content_type: "image/jpeg")
    story.update_column(:status, "scheduled")
    move story, "2026-11-20"
    assert_equal Time.zone.parse("2026-11-20 12:00"), story.reload.publish_at
    assert story.scheduled?
    assert_empty @facebook.calls
  end

  test "un ospite non trascina e non sposta" do
    guest = User.create!(first_name: "Ospite", last_name: "Prova", email: "ospite-calendario@example.com", password: "una-password-lunga-1")
    Membership.create!(user: guest, organization: @creola, role: "guest")
    sign_in guest
    get @back
    assert_select "a.evento[draggable=true]", 0
    assert_select "[data-calendar-move-target]", 0
    move posts(:mensa), "2026-11-20"
    assert_equal 12, posts(:mensa).reload.publish_at.day
  end
end
