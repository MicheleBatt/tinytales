module ApplicationHelper
  # La checklist dei lavori su sito e pagine social (pagina privata su claude.ai).
  # Si cambia con la variabile d'ambiente CHECKLIST_URL.
  CHECKLIST_URL = ENV.fetch("CHECKLIST_URL", "https://claude.ai/artifact/Tos8L3ykB7QKwQzQs2HGaK")

  def checklist_url = CHECKLIST_URL

  # L'informativa sulla privacy di TinyTales, la stessa indicata nell'app Meta (pagina pubblica su claude.ai;
  # il sorgente è docs/informativa-privacy/index.html). Si cambia con la variabile d'ambiente PRIVACY_URL.
  PRIVACY_URL = ENV.fetch("PRIVACY_URL", "https://claude.ai/artifact/HueCjNc7yxmgyJj18v74w8")

  def privacy_url = PRIVACY_URL

  # La freccia verso l'alto su un vassoio, per i campi che caricano file.
  UPLOAD_ICON = (%(<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="2" ) +
                 %(stroke-linecap="round" stroke-linejoin="round"><path d="M12 15V4"/><path d="m7 9 5-5 5 5"/>) +
                 %(<path d="M4 15v3a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-3"/></svg>)).html_safe.freeze

  # L'organizzazione in cui ci si trova, per la testata: non una appena compilata nel form e non ancora salvata,
  # né una eliminata (che si sta recuperando dal form «Nuova organizzazione»).
  def current_organization
    @organization if @organization&.persisted? && !@organization.deleted_in_database
  end

  # Un campo per caricare file, più gradevole di quello del browser: un riquadro tratteggiato in cui si clicca
  # o si trascinano i file, con il nome dei file scelti e, per un'immagine, l'anteprima (file_drop_controller.js).
  # Il blocco scrive il campo <input type="file"> vero, con gli attributi di file_input_data: trasparente, copre
  # tutto il riquadro, così il clic e il trascinamento arrivano a lui; resta quello del form, con il suo <label>.
  #   <%= file_drop(hint: "PNG o JPEG, fino a 10 MB") do %>
  #     <%= f.file_field :icon, class: "zona-file-campo", data: file_input_data %>
  #   <% end %>
  def file_drop(hint: nil, multiple: false, compact: false, &block)
    tag.div(class: [ "zona-file", ("zona-file-compatta" if compact) ], data: { controller: "file-drop",
              action: "dragenter->file-drop#over dragover->file-drop#over dragleave->file-drop#leave drop->file-drop#drop" }) do
      safe_join([
        capture(&block),
        tag.img(class: "zona-file-anteprima", alt: "", hidden: true, data: { file_drop_target: "preview" }),
        tag.span(class: "zona-file-icona", "aria-hidden": "true") { UPLOAD_ICON },
        tag.span(class: "zona-file-testi") do
          safe_join([
            tag.span(class: "zona-file-invito") { safe_join([ tag.strong(multiple ? "Scegli i file" : "Scegli un file"), " oppure trascinal#{multiple ? 'i' : 'o'} qui" ]) },
            tag.span(class: "zona-file-nome", data: { file_drop_target: "name" }) { hint.to_s }
          ])
        end
      ])
    end
  end

  # Gli attributi del campo file dentro file_drop (più eventuali altri, per esempio di un altro controller).
  # Le azioni degli altri controller vengono prima: se svuotano il campo dopo averlo letto (la galleria dei post),
  # il riquadro torna all'invito.
  def file_input_data(extra = {})
    extra = extra.dup
    actions = [ extra.delete(:action), "change->file-drop#show" ].compact.join(" ")
    { file_drop_target: "input", action: actions }.merge(extra)
  end
end
