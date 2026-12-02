# Per il report PDF dei post (e per Claude): una descrizione breve dell'organizzazione, sotto il nome,
# e la parte della premessa che è sua (finalità, contenuti, programmazione). Il resto del report è uguale per tutte.
#
# Alla Scuola dell'Infanzia di Creola vanno i testi che finora erano scritti nel modello del report.
class AddReportFieldsToOrganizations < ActiveRecord::Migration[8.1]
  CREOLA = "Scuola dell'Infanzia Santa Maria Goretti"

  def up
    add_column :organizations, :description, :string
    add_column :organizations, :report_preface, :text

    execute <<~SQL
      UPDATE organizations
      SET description = #{connection.quote("Creola di Saccolongo (PD) · scuola paritaria parrocchiale")},
          report_preface = #{connection.quote(CREOLA_PREFACE)}
      WHERE lower(name) = #{connection.quote(CREOLA.downcase)} AND description IS NULL AND report_preface IS NULL
    SQL
  end

  def down
    remove_column :organizations, :report_preface
    remove_column :organizations, :description
  end

  CREOLA_PREFACE = <<~MD.freeze
    ## Finalità delle pubblicazioni

    Lo scopo è garantire post e contenuti **frequenti e costanti, quasi uno al giorno**, per:

    - **informare** chi già ci conosce su quanto di bello viene fatto a scuola;
    - **incuriosire** chi si avvicina alla nostra realtà ma non è ancora dei nostri;
    - soprattutto, **dare visibilità pubblica** al fatto che la scuola c'è, esiste, è una realtà viva e vegeta e fa tantissime cose.

    > La visibilità delle attività mira a offrire alle famiglie tanti elementi per conoscere la nostra proposta e
    > **tanti motivi validi per scegliere la nostra scuola** piuttosto che altre: informazione e marketing insieme.
    > La costanza delle pubblicazioni fa crescere follower e interazioni, e con loro la visibilità della pagina.

    ## Contenuti dei post

    I post sono anzitutto **informativi**: raccontano la proposta didattica, le attività fatte a scuola e la scuola stessa
    (proposta educativa, ambienti, orari, calendario e tutto ciò che può interessare chi già ci segue e chi ancora non ci conosce).
    Accanto a questi ci sono i post che **promuovono le nostre iniziative**, specialmente quelle aperte anche agli esterni:
    open day, giornate aperte, merende aperte, attività di autofinanziamento, gite scolastiche e così via.

    ## Una programmazione in evoluzione

    L'elenco dei post e la programmazione dei prossimi mesi **cambieranno certamente**, in base alle iniziative e agli eventi
    che la direzione della scuola deciderà e programmerà in corso d'opera e che andranno fatti conoscere sui vari canali di comunicazione.
    Gli **avvisi sul sito web** della scuola vengono pubblicati automaticamente ogni volta che ci sono nuovi eventi proposti
    e confermati definitivamente dalla direzione e non ancora presenti sul sito.
  MD
end
