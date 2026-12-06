# Come Claude crea immagini e video, da mostrare nella scheda di ogni organizzazione: le sezioni di
# lib/assistant/istruzioni.md che lo descrivono, così come le riceve Claude, con i segnaposto resi leggibili
# (i percorsi veri dipendono dalla chat) e i linguaggi video nell'ordine del file.
module AssistantGuide
  INSTRUCTIONS = Rails.root.join("lib/assistant/istruzioni.md")
  SECTIONS = [ "Volti: sempre oscurati", "Grafiche: idea, impatto e bellezza", "Video" ].freeze
  PLACEHOLDERS = { "assistant_bin" => "bin/assistant", "outbox" => "CARTELLA_DI_LAVORO", "resources" => "lib/assistant/risorse",
                   "app_root" => "tinytales" }.freeze
  Section = Data.define(:title, :text)

  module_function

  def sections
    source = INSTRUCTIONS.read
    SECTIONS.map do |title|
      body = source[/^## #{Regexp.escape(title)}\n(.*?)(?=^## |\z)/m, 1].to_s
      Section.new(title:, text: readable(body))
    end
  end

  # Come lo vede Claude, ma senza i dati di una chat: i linguaggi al loro posto, i percorsi con un nome generico,
  # il «%%» del modello (che format trasforma in «%») già come «%».
  def readable(body)
    body.gsub("%{video_languages}") { VideoLanguages.text(random: nil) }
        .gsub(/%\{(\w+)\}/) { PLACEHOLDERS.fetch(Regexp.last_match(1), "…") }
        .gsub("%%", "%").strip
  end
end
