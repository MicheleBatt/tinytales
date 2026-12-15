require "test_helper"

# Senza il deposito temporaneo (VideoDepot), caricati direttamente, Instagram rifiuta i video più lunghi di 40 secondi
# (provato il 12/12/2026): Claude lo deve sapere quando il contenuto esce anche su Instagram, e solo allora.
# Con il deposito il limite non c'è, e le istruzioni non ne parlano.
class InstagramVideoLimitTest < ActiveSupport::TestCase
  setup do
    VideoDepot.enabled = false
    @conversation = organizations(:creola).assistant_conversations.create!(token: SecureRandom.uuid)
  end

  teardown do
    VideoDepot.enabled = nil
    FileUtils.rm_rf(@conversation.outbox)
  end

  test "le istruzioni della chat hanno la regola, che vale più delle altre durate" do
    system = AssistantRunner.new(@conversation).system_prompt
    assert_includes system, "**Instagram: al massimo 40 secondi, sempre.**"
    assert_includes system, "Se il contenuto non esce su Instagram, il limite non vale"
    assert_includes AssistantRunner.new(@conversation, form_state: { kind: "story" }).system_prompt,
                    "(40 se la storia esce anche su Instagram)"
  end

  test "la richiesta dice se il contenuto esce su Instagram, dalle pagine scelte nel form" do
    with_instagram = AssistantRunner.new(@conversation, form_state: { pages: [ "facebook: Scuola", "instagram: scuola" ] }).prompt("Fai un video")
    assert_includes with_instagram, "Pagine social: facebook: Scuola, instagram: scuola"
    assert_includes with_instagram, "Video: al massimo 40 secondi, perché esce anche su Instagram"

    only_facebook = AssistantRunner.new(@conversation, form_state: { pages: [ "facebook: Scuola" ] }).prompt("Fai un video")
    assert_includes only_facebook, "Video: Instagram non è fra le pagine scelte, il limite dei 40 secondi non vale"
  end

  test "le proposte lo sanno dalle pagine abilitate dell'organizzazione" do
    batch = PostSuggestionBatch.new(SecureRandom.uuid, organizations(:creola))
    instagram = social_pages(:instagram)
    instagram.update_columns(external_id: nil)
    assert_includes SuggestionRunner.new(batch).prompt, "[Video]\nInstagram non è fra le pagine abilitate: il limite dei 40 secondi non vale."

    instagram.update!(external_id: "17841400000000000", access_token: "token-di-prova")
    assert_includes SuggestionRunner.new(PostSuggestionBatch.new(batch.token, organizations(:creola).reload)).prompt,
                    "[Video]\nLe bozze escono anche su Instagram: ogni video dura al massimo 40 secondi"
    assert_includes SuggestionRunner.new(batch).system_prompt, "**Instagram: al massimo 40 secondi, sempre.**"
  ensure
    batch&.discard!
  end

  test "con il deposito temporaneo il limite sparisce da istruzioni, richiesta e proposte" do
    VideoDepot.enabled = true
    assert_nil SocialPublishers::Instagram.video_seconds_limit

    system = AssistantRunner.new(@conversation).system_prompt
    assert_no_match(/Instagram: al massimo|se il contenuto esce anche su Instagram: vedi/, system)
    assert_includes system, "Per la durata del video intero\n  vedi «Durata»; il massimo tecnico è 15 minuti"
    assert_no_match(/se la storia esce anche su Instagram/, AssistantRunner.new(@conversation, form_state: { kind: "story" }).system_prompt)

    request = AssistantRunner.new(@conversation, form_state: { pages: [ "instagram: scuola" ] }).prompt("Fai un video")
    assert_no_match(/^Video:/, request)
    assert_match(/Pagine social: instagram: scuola\nFile già allegati/, request)

    batch = PostSuggestionBatch.new(SecureRandom.uuid, organizations(:creola))
    assert_no_match(/\[Video\]/, SuggestionRunner.new(batch).prompt)
    assert_no_match(/se esce anche su Instagram/, SuggestionRunner.new(batch).system_prompt)
  ensure
    batch&.discard!
  end
end
