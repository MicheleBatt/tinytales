# Le istruzioni per Claude specifiche di ogni organizzazione: chi è, a chi si rivolge, tono, colori, logo,
# ritmo delle pubblicazioni. Le istruzioni generali (lib/assistant/istruzioni.md e proposte.md) valgono per tutte.
#
# Alla Scuola dell'Infanzia di Creola vanno le regole che finora erano scritte nelle istruzioni generali.
class AddAssistantInstructionsToOrganizations < ActiveRecord::Migration[8.1]
  CREOLA = "Scuola dell'Infanzia Santa Maria Goretti"

  def up
    add_column :organizations, :assistant_instructions, :text

    resources = Rails.root.join("lib/assistant/risorse")
    execute <<~SQL
      UPDATE organizations SET assistant_instructions = #{connection.quote(creola_instructions(resources))}
      WHERE lower(name) = #{connection.quote(CREOLA.downcase)} AND assistant_instructions IS NULL
    SQL
  end

  def down
    remove_column :organizations, :assistant_instructions
  end

  private

  def creola_instructions(resources)
    <<~MD
      **Chi siamo e a chi parliamo.** Siamo la Scuola dell'Infanzia Santa Maria Goretti di Creola di Saccolongo.
      Le pagine social parlano alle famiglie dei bambini, a quelle che cercano una scuola dell'infanzia
      e alla comunità del paese.

      **Tono.** Vivace, gioioso, caldo, adatto a una scuola dell'infanzia e alle sue famiglie. Anche la musica dei video:
      allegra, giocosa, dolce o serena, adatta ai bambini.

      **Grafiche.**
      - Non ricopiare lo schema della locandina dell'Open Day (fascia bianca, titolo blu con bordo giallo,
        cerchi colorati negli angoli): è una sola delle tante possibilità, e l'hanno già usata diverse grafiche.
      - I colori della locandina (arancio `#E8654A`, blu `#4A6FB5`, giallo `#F7B84B`) usali solo se servono davvero,
        per esempio per richiamare l'Open Day.

      **Logo della scuola**, tre versioni ad alta risoluzione (usa queste, non il logo caricato nell'app):
      - `#{resources}/logo_trasparente.png`: fuori dal disegno è trasparente, i bambini restano bianchi. Va bene su fondi
        chiari, colori pastello e foto luminose;
      - `#{resources}/logo_disegno.png`: con lo sfondo bianco, per fondi bianchi;
      - `#{resources}/logo_completo.png`: il logo ufficiale completo, disegno più il nome «Scuola dell'Infanzia
        Santa Maria Goretti – Creola di Saccolongo», quadrato e su fondo bianco. Usalo quando nella grafica serve
        anche il nome della scuola (per esempio come firma in fondo); va su fondo bianco o dentro un riquadro bianco
        arrotondato, non in un cerchio. Il nome della scuola può comparire anche nel testo della grafica, se serve.

      Sui fondi scuri o sulle foto piene di dettagli le linee marroni del logo si leggono poco: mettilo in un bollino chiaro.
      Dentro un bollino usa **sempre `logo_trasparente.png`**, mai quello con lo sfondo bianco: è un rettangolo,
      e in un cerchio i suoi angoli escono dal bordo.

      **Dove trovare gli argomenti.** Nel sito della scuola (la cartella di contesto): il calendario
      (`orari_calendario.html`), gli avvisi (`avvisi.html`, `index.html`), le pagine sulla scuola e le foto in `assets/images/`.
      Tieni conto di festività, chiusure e vacanze del calendario scolastico.

      **Quando pubblicare.** Di solito martedì o giovedì alle 20.30, salvo scadenze o eventi che chiedono un altro momento;
      se nella memoria del progetto c'è un piano dei contenuti, segui quello.

      **Facebook e Instagram.** Le foto e i video della pagina Facebook comprendono anche quelli degli anni passati,
      caricati dalle maestre. Instagram per ora non è collegato: se te lo chiedono, spiega che serve che le maestre
      colleghino il profilo Instagram alla pagina Facebook.
    MD
  end
end
