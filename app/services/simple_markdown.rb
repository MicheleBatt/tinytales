# Un Markdown minimo e sicuro, per i testi scritti nel form di un'organizzazione o da Claude
# (premessa del report, profilo comunicativo):
# - righe «# titolo» (anche «##», «###») per i titoli;
# - righe «- », «* » o «1. » per gli elenchi (una riga rientrata subito dopo continua la voce);
# - righe «> » per un riquadro in evidenza;
# - **grassetto** e `codice`; una riga vuota separa i paragrafi.
# Tutto il resto è testo: l'HTML scritto nel testo viene mostrato com'è, mai interpretato.
module SimpleMarkdown
  module_function

  # heading: come scrivere un titolo, dato il suo testo già pronto (HTML sicuro) e il livello (1, 2, 3…).
  def to_html(text, heading: ->(html, level) { "<h#{level + 2}>#{html}</h#{level + 2}>" })
    out = []
    paragraph = []
    list = nil
    quote = []
    flush = lambda do
      out << "<p>#{paragraph.join(' ')}</p>" if paragraph.any?
      out << "<#{list[:tag]}>#{list[:items].map { |item| "<li>#{item}</li>" }.join}</#{list[:tag]}>" if list
      out << %(<div class="evidenza"><p>#{quote.join(' ')}</p></div>) if quote.any?
      paragraph = []
      list = nil
      quote = []
    end

    text.to_s.strip.each_line do |raw|
      line = raw.strip
      if line.empty?
        flush.call
      elsif (match = line.match(/\A(#{'#'}{1,4})\s+(.+)\z/))
        flush.call
        out << heading.call(inline(match[2].delete_suffix("#").strip), match[1].size)
      elsif (match = line.match(/\A(?:[-*•]|(\d+)[.)])\s+(.+)\z/))
        tag = match[1] ? "ol" : "ul"
        flush.call if paragraph.any? || quote.any? || (list && list[:tag] != tag)
        list ||= { tag:, items: [] }
        list[:items] << inline(match[2])
      elsif list && raw.match?(/\A[ \t]+\S/)
        # Una riga rientrata subito dopo una voce d'elenco ne è il seguito, non un paragrafo nuovo.
        list[:items][-1] = "#{list[:items][-1]} #{inline(line)}"
      elsif line.start_with?(">")
        flush.call if paragraph.any? || list
        quote << inline(line.sub(/\A>\s?/, ""))
      else
        flush.call if list || quote.any?
        paragraph << inline(line)
      end
    end
    flush.call
    out.join.html_safe
  end

  def inline(text)
    ERB::Util.html_escape(text).to_str
             .gsub(/\*\*(.+?)\*\*/, '<strong>\1</strong>')
             .gsub(/`([^`]+)`/, '<code>\1</code>')
  end
end
