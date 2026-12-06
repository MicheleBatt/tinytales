# I linguaggi video fra cui Claude sceglie (lib/assistant/linguaggi_video.md): un'introduzione e una scheda per linguaggio
# («### Nome»). Entrano nelle istruzioni di chat e proposte con %{video_languages}, in un ordine diverso a ogni avvio:
# un modello tende a preferire ciò che legge per primo, e l'ordine non deve pesare sulla scelta.
module VideoLanguages
  FILE = Rails.root.join("lib/assistant/linguaggi_video.md")
  # summary: la riga «Sa fare» della scheda, per mostrarla nella scheda dell'organizzazione.
  Language = Data.define(:name, :summary, :text)

  module_function

  def intro = FILE.read.split(/^### /, 2).first.strip

  def languages
    FILE.read.split(/^### /).drop(1).map do |chunk|
      name, body = chunk.split("\n", 2)
      quote = body.to_s.lines.take_while { |line| !line.start_with?("- ") }.join(" ")
      summary = quote.gsub(/^\s*>\s?/, "").sub("**Sa fare:**", "").squish.sub(/\A./, &:upcase)
      Language.new(name: name.strip, summary:, text: "### #{name.strip}\n#{body.to_s.strip}")
    end
  end

  def names = languages.map(&:name)

  DEMOS = Rails.root.join("app/assets/videos")

  # Il video d'esempio di un linguaggio, se c'è (app/assets/videos/linguaggi/<nome-del-linguaggio>.mp4), per asset_path.
  def demo(language)
    path = "linguaggi/#{language.name.parameterize}.mp4"
    path if DEMOS.join(path).file?
  end

  # La sua copertina, il primo fotogramma (app/assets/images/linguaggi/<nome>.jpg): si vede anche prima del play.
  def demo_poster(language) = "linguaggi/#{language.name.parameterize}.jpg"

  # Il testo per le istruzioni: introduzione e schede mescolate (senza random, nell'ordine del file).
  def text(random: Random.new)
    list = random ? languages.shuffle(random:) : languages
    ([ intro ] + list.map(&:text)).join("\n\n")
  end
end
