require "test_helper"

# I linguaggi video: un file solo, con una scheda per linguaggio, che entra nelle istruzioni in ordine casuale.
class VideoLanguagesTest < ActiveSupport::TestCase
  NAMES = [ "Diaporama editoriale", "Manifesto tipografico", "Piano sequenza", "Dittico", "Mosaico che si compone",
            "Documentario", "Il dato protagonista", "Duotono", "Schede di presentazione", "Racconto in capitoli",
            "Mostra con passe-partout" ].freeze

  test "undici linguaggi, descritti per obiettivo e materiale, con logo ed errore tipico" do
    assert_equal NAMES, VideoLanguages.names
    VideoLanguages.languages.each do |language|
      [ "**Sa fare:**", "**Materiale:**", "**Come si costruisce:**", "**Regole di qualità:**", "**Logo:**", "**Errore tipico:**" ].each do |part|
        assert_includes language.text, part, "#{language.name}: manca #{part}"
      end
    end
    VideoLanguages.languages.each do |language|
      assert language.summary.present?, language.name
      assert_no_match(/\*\*|\A>|Materiale/, language.summary, "#{language.name}: solo la frase «Sa fare»")
    end
    assert_match(/\AColpire con un linguaggio grafico forte.*Osa molto/, VideoLanguages.languages.find { |l| l.name == "Duotono" }.summary)
    assert_equal VideoLanguages.names, VideoLanguages.text(random: nil).scan(/^### (.+)$/).flatten, "senza random, l'ordine del file"
    VideoLanguages.languages.each do |language|
      assert VideoLanguages.demo(language), "#{language.name}: manca il video d'esempio in app/assets/videos/linguaggi"
      assert Rails.root.join("app/assets/images", VideoLanguages.demo_poster(language)).file?, "#{language.name}: manca la copertina"
    end
    assert_match "una tavolozza, non una gabbia", VideoLanguages.intro
    assert_match "inventarne uno nuovo", VideoLanguages.intro
  end

  test "ordine diverso a ogni avvio, stesse schede, introduzione sempre in testa" do
    orders = (1..6).map { |seed| VideoLanguages.text(random: Random.new(seed)).scan(/^### (.+)$/).flatten }
    assert orders.uniq.size > 1, "l'ordine cambia"
    orders.each { |order| assert_equal NAMES.sort, order.sort }
    assert VideoLanguages.text.start_with?(VideoLanguages.intro)
  end

  test "il testo si può inserire nella sezione Video delle istruzioni senza romperla" do
    text = VideoLanguages.text
    assert_no_match(/^## /, text, "un titolo «## » chiuderebbe la sezione Video, che le proposte ritagliano")
    assert_not_includes text, "%{"
    assert_not_includes text, "%%", "il file non passa da format: un % si scrive semplice"
  end
end
