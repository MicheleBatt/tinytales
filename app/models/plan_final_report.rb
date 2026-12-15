# Il bilancio finale di un piano editoriale (fase 4): lo scrive Claude alla chiusura del piano nel file bilancio.md
# della cartella di lavoro, in markdown, con quattro sezioni fisse. L'app lo controlla, lo salva sul piano
# (EditorialPlan#final_report), lo mette nel PDF del bilancio (PlanReport) e lo dà al Claude del piano successivo
# come memoria (PlanRunner#previous_plans).
module PlanFinalReport
  FILE = "bilancio.md"
  MAX_LENGTH = 12_000
  SECTIONS = [ "Com'è andata", "Che cosa ha funzionato", "Che cosa non ha funzionato", "Lezioni per il prossimo piano" ].freeze
  LESSONS = SECTIONS.last

  module_function

  # Gli errori del testo (vuoto se va bene).
  def check(text)
    text = text.to_s.strip
    return [ "Il bilancio è vuoto." ] if text.empty?

    errors = []
    errors << "Il bilancio è troppo lungo (al massimo #{MAX_LENGTH} caratteri)." if text.length > MAX_LENGTH
    missing = SECTIONS.reject { |title| headings(text).include?(normalize(title)) }
    errors << "Mancano le sezioni: #{missing.map { |title| "«## #{title}»" }.join(', ')}." if missing.any?
    errors << "La sezione «#{LESSONS}» è vuota." if missing.exclude?(LESSONS) && section(text, LESSONS).blank?
    if text.lines.any? { |line| line.match?(/\A\s*\|.*\|\s*\z/) }
      errors << "Niente tabelle: l'app non le sa mostrare (i numeri degli obiettivi sono già in tabella nel PDF). Usa elenchi."
    end
    errors
  end

  # Il testo di una sezione (senza il titolo), o nil.
  def section(text, title)
    lines = text.to_s.lines
    start = lines.index { |line| heading(line) == normalize(title) } or return
    rest = lines[(start + 1)..]
    stop = rest.index { |line| line.match?(/\A##?\s/) } || rest.size
    rest.first(stop).join.strip.presence
  end

  def lessons(text) = section(text, LESSONS)

  def headings(text) = text.lines.filter_map { |line| heading(line) }
  def heading(line) = (normalize(Regexp.last_match(1)) if line =~ /\A##\s+(.+?)\s*#*\s*\z/)
  def normalize(title) = title.to_s.downcase.tr("’", "'").gsub(/[^\p{L}\p{N}' ]/, "").squeeze(" ").strip
end
