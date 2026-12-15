# La proposta di piano editoriale che Claude scrive nella conversazione guidata, come file piano.json nella cartella
# di lavoro della chat:
#
#   { "titolo": "…", "inizio": "2027-01-11", "fine": "2027-02-07",
#     "documento": "Markdown: diagnosi, strategia, calendario di massima, che cosa serve da voi…",
#     "scelte_divergenti": "Markdown, anche vuoto: le scelte della persona contrarie alla raccomandazione, con il motivo",
#     "obiettivi": [ { "social": "facebook", "misura": "followers", "obiettivo": 70, "motivo": "…" }, … ],
#     "calendario": [ { "giorno": "2027-01-12", "ora": "18:30", "social": ["facebook", "instagram"], "formato": "album",
#                       "rubrica": "…", "idea": "…" }, … ] }
#
# check controlla tutto senza salvare (lo usa anche Claude con bin/assistant piano); apply! la salva sul piano
# in preparazione, al posto della proposta precedente. Le date si decidono nella conversazione: nessuna durata fissa.
class PlanProposal
  FILE = "piano.json"
  MAX_DOCUMENT = 60_000
  MAX_GOALS = 30
  MAX_SLOTS = 300
  MAX_IDEA = 1_000

  attr_reader :errors

  def initialize(plan, data, today: Date.current)
    @plan = plan
    @data = data.is_a?(Hash) ? data : {}
    @today = today
    @errors = []
    @errors << "Il file non contiene un oggetto JSON." unless data.is_a?(Hash)
  end

  def self.read(plan, path, today: Date.current)
    new(plan, JSON.parse(File.read(path)), today:)
  rescue JSON::ParserError => e
    new(plan, nil, today:).tap { |proposal| proposal.errors.replace([ "Il file non è un JSON valido: #{e.message.lines.first.strip}" ]) }
  end

  def valid?
    check if @checked.nil?
    errors.empty?
  end

  def title = @data["titolo"].to_s.squish
  def document = @data["documento"].to_s.strip
  def deviations = @data["scelte_divergenti"].to_s.strip.presence
  def starts_on = date("inizio")
  def ends_on = date("fine")

  # [{ social_page:, metric:, target:, rationale: }, …]
  def goals
    Array(@data["obiettivi"]).filter_map do |raw|
      next unless raw.is_a?(Hash)

      page = pages[raw["social"].to_s.downcase.strip]
      { social_page: page, platform: raw["social"].to_s, metric: raw["misura"].to_s.strip, target: number(raw["obiettivo"]),
        rationale: raw["motivo"].to_s.strip.presence }
    end
  end

  # [{ publish_at:, platforms:, format:, rubric:, idea:, day:, time: }, …], nell'ordine del file.
  def slots
    Array(@data["calendario"]).filter_map do |raw|
      next unless raw.is_a?(Hash)

      day = (Date.iso8601(raw["giorno"].to_s) rescue nil)
      time = raw["ora"].to_s.strip.tr(".", ":")
      publish_at = Time.zone.parse("#{day} #{time}") if day && time.match?(/\A([01]?\d|2[0-3]):[0-5]\d\z/)
      { id: raw["id"], day:, time:, publish_at:, platforms: Array(raw["social"]).map { |p| p.to_s.downcase.strip }.uniq,
        format: raw["formato"].to_s.downcase.strip, rubric: raw["rubrica"].to_s.squish.presence, idea: raw["idea"].to_s.strip }
    end
  end

  def check
    @checked = true
    return errors if errors.any?

    errors << "Manca il titolo." if title.blank?
    errors << "Manca il documento del piano." if document.blank?
    errors << "Il documento è troppo lungo (al massimo #{MAX_DOCUMENT} caratteri)." if document.length > MAX_DOCUMENT
    errors << "Data di inizio mancante o non valida (formato AAAA-MM-GG)." unless starts_on
    errors << "Data di fine mancante o non valida (formato AAAA-MM-GG)." unless ends_on
    errors << "La data di inizio (#{starts_on}) è già passata: oggi è il #{@today}." if starts_on && starts_on < @today
    errors << "La fine viene prima dell'inizio." if starts_on && ends_on && ends_on < starts_on
    check_goals
    check_slots
    errors
  end

  # Salva la proposta sul piano in preparazione, al posto della precedente.
  def apply!
    raise ArgumentError, errors.join(" ") unless valid?
    raise ArgumentError, "Il piano non è in preparazione." unless @plan.preparing?

    EditorialPlan.transaction do
      @plan.goals.delete_all
      @plan.update!(title:, starts_on:, ends_on:, document:, deviations:)
      goals.each { |goal| @plan.goals.create!(goal.slice(:social_page, :metric, :target, :rationale)) }
      @plan.slots.delete_all
      slots.each { |slot| @plan.slots.create!(slot.slice(:publish_at, :platforms, :format, :rubric, :idea)) }
    end
  end

  def summary
    "«#{title}», dal #{starts_on} al #{ends_on} (#{(ends_on - starts_on).to_i + 1} giorni), #{goals.size} obiettivi, #{slots.size} caselle nel calendario"
  end

  private

  def check_goals
    list = goals
    errors << "Serve almeno un obiettivo." if list.empty?
    errors << "Troppi obiettivi (al massimo #{MAX_GOALS})." if list.size > MAX_GOALS
    list.each_with_index do |goal, index|
      where = "Obiettivo #{index + 1}"
      if goal[:social_page].nil?
        errors << "#{where}: social «#{goal[:platform]}» sconosciuto. Si usano: #{pages.keys.join(', ')}."
        next
      end
      unless EditorialPlanGoal::METRICS.key?(goal[:metric])
        errors << "#{where}: misura «#{goal[:metric]}» sconosciuta. Si usano: #{EditorialPlanGoal::METRICS.keys.join(', ')}."
        next
      end
      errors << "#{where}: #{goal[:metric]} non è misurabile su #{goal[:social_page].platform_label}." unless PlanMeasure.available?(goal[:social_page], goal[:metric])
      errors << "#{where}: l'obiettivo dev'essere un numero non negativo." unless goal[:target]&.>=(0)
    end
    duplicates = list.group_by { |goal| [ goal[:social_page]&.id, goal[:metric] ] }.select { |_, same| same.size > 1 }
    duplicates.each_key { |(_, metric)| errors << "La misura #{metric} compare due volte per lo stesso social." }
  end

  def check_slots
    list = slots
    errors << "Manca il calendario: serve almeno una casella." if list.empty?
    errors << "Troppe caselle (al massimo #{MAX_SLOTS})." if list.size > MAX_SLOTS
    list.each_with_index { |slot, index| check_slot(slot, "Casella #{index + 1}") }
  end

  def check_slot(slot, where)
    if slot[:day].nil? then errors << "#{where}: giorno mancante o non valido (AAAA-MM-GG)."
    elsif starts_on && ends_on && !(starts_on..ends_on).cover?(slot[:day])
      errors << "#{where}: il #{slot[:day]} è fuori dal periodo del piano (#{starts_on} – #{ends_on})."
    end
    errors << "#{where}: ora mancante o non valida (HH:MM)." if slot[:day] && slot[:publish_at].nil?
    errors << "#{where}: il #{slot[:day]} alle #{slot[:time]} è già passato." if slot[:publish_at]&.<=(Time.current)
    errors << "#{where}: mancano i social." if slot[:platforms].empty?
    unknown = slot[:platforms] - pages.keys
    errors << "#{where}: social sconosciuti (#{unknown.join(', ')}). Si usano: #{pages.keys.join(', ')}." if unknown.any?
    unless EditorialPlanSlot::FORMATS.key?(slot[:format])
      errors << "#{where}: formato «#{slot[:format]}» sconosciuto. Si usano: #{EditorialPlanSlot::FORMATS.keys.join(', ')}."
    end
    errors << "#{where}: Instagram non pubblica post di solo testo." if slot[:format] == "testo" && slot[:platforms].include?("instagram")
    errors << "#{where}: manca l'idea." if slot[:idea].blank?
    errors << "#{where}: l'idea è troppo lunga (al massimo #{MAX_IDEA} caratteri)." if slot[:idea].length > MAX_IDEA
  end

  def pages = (@pages ||= @plan.organization.social_pages.index_by(&:platform))

  def date(key) = (Date.iso8601(@data[key].to_s) rescue nil)

  def number(value)
    BigDecimal(value.to_s.tr(",", ".")) if value.is_a?(Numeric) || value.to_s.match?(/\A\s*\d+([.,]\d+)?\s*\z/)
  end
end
