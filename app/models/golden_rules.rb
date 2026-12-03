# Le regole d'oro della comunicazione (lib/assistant/regole_doro.md): uguali per ogni organizzazione e fisse,
# entrano nelle istruzioni di Claude (chat, proposte, analisi del contesto) e si mostrano, in sola lettura,
# nella scheda di ogni organizzazione. Il file è uno solo, così quello che si legge è quello che Claude riceve.
module GoldenRules
  FILE = Rails.root.join("lib/assistant/regole_doro.md")

  # numero, titolo, sintesi («> **In breve:** …») e testo completo di una regola (Markdown).
  Rule = Data.define(:number, :title, :summary, :text)

  module_function

  # Il testo intero, come lo riceve Claude.
  def text = FILE.read.strip

  # L'introduzione, prima della prima regola, senza il titolo «## Le regole d'oro».
  def intro = text.split(/^### /, 2).first.sub(/\A## .*\n/, "").strip

  def rules
    text.split(/^### /).drop(1).map do |section|
      heading, body = section.split("\n", 2)
      number, title = heading.strip.match(/\A(\d+)\.\s+(.+)\z/).captures
      summary = body[/^> \*\*In breve:\*\*\s*(.+)$/, 1].to_s.strip
      Rule.new(number: number.to_i, title:, summary:, text: body.sub(/^> \*\*In breve:\*\*.*\n/, "").strip)
    end
  end
end
