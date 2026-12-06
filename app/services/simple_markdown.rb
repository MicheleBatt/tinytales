# Un Markdown minimo e sicuro, per i testi scritti nel form di un'organizzazione o da Claude
# (premessa del report, profilo comunicativo):
# - righe «# titolo» (anche «##», «###») per i titoli;
# - righe «- », «* » o «1. » per gli elenchi (una riga rientrata subito dopo continua la voce);
# - righe «> » per un riquadro in evidenza;
# - **grassetto** e `codice`; righe fra ``` per un blocco di codice; una riga vuota separa i paragrafi.
# Tutto il resto è testo: l'HTML scritto nel testo viene mostrato com'è, mai interpretato.
module SimpleMarkdown
  module_function

  # heading: come scrivere un titolo, dato il suo testo già pronto (HTML sicuro) e il livello (1, 2, 3…).
  def to_html(text, heading: ->(html, level) { "<h#{level + 2}>#{html}</h#{level + 2}>" })
    out = []
    paragraph = []
    list = nil
    quote = []
    code = nil # le righe di un blocco ``` aperto, così come sono
    flush = lambda do
      # Il testo si formatta a blocco intero, così un **grassetto** che va a capo resta un grassetto.
      out << "<p>#{inline(paragraph.join(' '))}</p>" if paragraph.any?
      out << "<#{list[:tag]}>#{list[:items].map { |item| "<li>#{inline(item)}</li>" }.join}</#{list[:tag]}>" if list
      out << %(<div class="evidenza"><p>#{inline(quote.join(' '))}</p></div>) if quote.any?
      paragraph = []
      list = nil
      quote = []
    end

    text.to_s.strip.each_line do |raw|
      line = raw.strip
      if code
        if line.start_with?("```")
          out << "<pre><code>#{ERB::Util.html_escape(code.join).to_str.chomp}</code></pre>"
          code = nil
        else
          code << raw
        end
      elsif line.start_with?("```")
        flush.call
        code = []
      elsif line.empty?
        flush.call
      elsif (match = line.match(/\A(#{'#'}{1,4})\s+(.+)\z/))
        flush.call
        out << heading.call(inline(match[2].delete_suffix("#").strip), match[1].size)
      elsif (match = line.match(/\A(?:[-*•]|(\d+)[.)])\s+(.+)\z/))
        tag = match[1] ? "ol" : "ul"
        flush.call if paragraph.any? || quote.any? || (list && list[:tag] != tag)
        list ||= { tag:, items: [] }
        list[:items] << match[2]
      elsif list && raw.match?(/\A[ \t]+\S/)
        # Una riga rientrata subito dopo una voce d'elenco ne è il seguito, non un paragrafo nuovo.
        list[:items][-1] = "#{list[:items][-1]} #{line}"
      elsif line.start_with?(">")
        flush.call if paragraph.any? || list
        quote << line.sub(/\A>\s?/, "")
      else
        flush.call if list || quote.any?
        paragraph << line
      end
    end
    flush.call
    out << "<pre><code>#{ERB::Util.html_escape(code.join).to_str.chomp}</code></pre>" if code # blocco non chiuso
    out.join.html_safe
  end

  def inline(text)
    ERB::Util.html_escape(text).to_str
             .gsub(/\*\*(.+?)\*\*/, '<strong>\1</strong>')
             .gsub(/`([^`]+)`/, '<code>\1</code>')
  end
end
