# I grafici delle statistiche di una pagina social: gli stessi nella scheda dell'organizzazione e nel PDF.
module PageStatsHelper
  Chart = Data.define(:kind, :title, :points, :label, :number, :detail, :note)

  def page_stats_charts(stats)
    daily = stats.daily?
    unit = ->(plural) { daily ? plural : "#{plural} in 7 giorni" }
    each_point = daily ? "Ogni punto è un giorno." : "Ogni punto somma i 7 giorni prima."
    change = stats.followers_change
    [
      Chart.new(kind: :followers, title: "Follower", points: stats.followers, label: "follower", number: stats.followers_now,
                detail: (change && "#{change.positive? ? '+' : ''}#{stats_number(change)} nel periodo"), note: "Il totale a fine giornata."),
      Chart.new(kind: :views, title: "Visualizzazioni", points: stats.series(:views), label: unit.("visualizzazioni"),
                number: stats.total(:views), detail: "nel periodo",
                note: "Quante volte sono stati visti i contenuti della pagina. #{each_point}"),
      Chart.new(kind: :reach, title: "Persone raggiunte", points: stats.series(:reach), label: unit.("persone"),
                number: stats.reach_last_week, detail: "negli ultimi 7 giorni",
                note: daily ? "Le persone diverse che hanno visto i contenuti, giorno per giorno." :
                              "Le persone diverse che hanno visto i contenuti in 7 giorni: chi torna più volte conta una volta sola."),
      Chart.new(kind: :engagements, title: "Interazioni", points: stats.series(:engagements), label: unit.("interazioni"),
                number: stats.total(:engagements), detail: "nel periodo",
                note: "Reazioni, commenti, condivisioni e clic sui post. #{each_point}"),
      Chart.new(kind: :page_visits, title: "Visite alla pagina", points: stats.series(:page_visits), label: unit.("visite"),
                number: stats.total(:page_visits), detail: "nel periodo",
                note: "Quante volte qualcuno ha aperto la pagina. #{each_point}")
    ]
  end

  # Un numero con la virgola all'italiana: 12,5.
  def stats_decimal(value, digits = 1) = value && number_with_precision(value, precision: digits, separator: ",", delimiter: ".")
end
