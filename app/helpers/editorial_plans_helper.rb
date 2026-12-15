# Numeri e stati dei piani editoriali nelle pagine.
module EditorialPlansHelper
  STATUS_PILLS = { "preparing" => "pill-draft", "active" => "pill-scheduled", "completed" => "pill-published", "cancelled" => "pill-neutra" }.freeze

  def plan_status_pill(plan) = tag.span(plan.status_label, class: [ "pill", STATUS_PILLS.fetch(plan.status) ])

  # 54 · 12,5 · — (le medie con un decimale, gli interi senza).
  def plan_value(value)
    return "—" if value.nil?

    value = value.to_d
    number_with_precision(value, precision: value.frac.zero? ? 0 : 1, delimiter: ".", separator: ",")
  end

  # «dal 14 dicembre 2026 al 10 gennaio 2027 · 28 giorni», oppure «date da definire».
  # Un campo di una casella (EditorialPlanSlot, o i valori nuovi proposti da Claude) come testo, per le modifiche.
  def slot_field_text(slot, field)
    value = slot.is_a?(EditorialPlanSlot) ? slot.public_send(field) : slot[field]
    case field
    when :publish_at then l(value, format: "%a %-d %b, %H:%M")
    when :platforms then value.map { |platform| SocialPage::PLATFORMS.fetch(platform, platform) }.join(" e ")
    when :format then EditorialPlanSlot::FORMATS.fetch(value, [ value ]).first
    when :rubric then value.presence || "nessuna"
    else value
    end
  end

  def plan_period(plan)
    return "date da definire" unless plan.period

    "dal #{l(plan.starts_on, format: '%-d %B %Y')} al #{l(plan.ends_on, format: '%-d %B %Y')} · " \
      "#{pluralize(plan.duration_days, 'giorno', plural: 'giorni')}"
  end
end
