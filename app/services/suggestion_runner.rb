# Claude Code in background per «Proponi con Claude»: stesso motore e stessi permessi della chat
# (legge contesto dell'organizzazione, app; scrive solo nella cartella di lavoro; post in sola lettura con bin/assistant),
# ma con istruzioni proprie, più tempo a disposizione e senza riprendere conversazioni precedenti.
class SuggestionRunner < AssistantRunner
  INSTRUCTIONS = Rails.root.join("lib/assistant/proposte.md")
  TIMEOUT = 40.minutes

  def initialize(batch, today: Date.current)
    super(batch)
    @today = today
  end

  def command
    super.tap { |cmd| cmd[cmd.index("--max-turns") + 1] = "200" }
  end

  def system_prompt
    format(INSTRUCTIONS.read, **prompt_values, max_proposals: PostSuggestionBatch::MAX_PROPOSALS) + "\n\n" + graphics_rules
  end

  # Le regole su grafiche, video e foto da Facebook e dal sito di contesto sono quelle della chat:
  # le prendiamo da lì, così restano uguali. Le regole d'oro proposte.md le ha già (%{golden_rules}).
  def graphics_rules
    text = format(AssistantRunner::INSTRUCTIONS.read, **prompt_values)
    [ "Grafiche", "Video", "Foto e video della pagina Facebook", "Foto e video dei siti di contesto" ]
      .map { |title| text[/^## #{Regexp.escape(title)}.*?(?=^## )/m].to_s }.join
  end

  # Stessa firma di AssistantRunner#prompt, che run chiama con la storia della chat: qui si parte sempre da zero.
  def prompt(_message = nil, _attachments = [], history: nil)
    last = @today + PostSuggestionBatch::HORIZON
    <<~TXT
      [Richiesta]
      Oggi è #{I18n.l(@today, format: :long)}. Esamina il periodo da oggi a #{I18n.l(last, format: :long)}
      e proponi i nuovi post e le nuove storie che ritieni opportuni, come descritto nelle istruzioni.

      [Post e storie già presenti nell'app, per data]
      #{existing_posts}
      #{"\n[Video]\n#{video_limit_note}" if video_limit_note}
    TXT
  end

  # Le bozze escono su tutte le pagine abilitate; quella di una casella del piano, sui social della casella.
  # Senza limite (deposito temporaneo dei video) niente sezione.
  def video_limit_note
    return unless (seconds = SocialPublishers::Instagram.video_seconds_limit)

    if organization.publishing_pages.any? { |page| page.platform == "instagram" }
      "Le bozze escono anche su Instagram: ogni video dura al massimo #{seconds} secondi (vedi «Durata»). " \
        "Fa eccezione solo una proposta per una casella del piano che non esce su Instagram."
    else
      "Instagram non è fra le pagine abilitate: il limite dei #{seconds} secondi non vale."
    end
  end

  private

  def existing_posts
    organization.posts.order(Arel.sql("publish_at NULLS FIRST"), :id).map do |post|
      date = post.publish_at ? I18n.l(post.publish_at, format: :long) : "senza data"
      "- id #{post.id} · #{post.story? ? 'storia' : 'post'} · #{PostsController.helpers.status_label(post.status, story: post.story?)} · #{date} · #{post.title}"
    end.join("\n").presence || "(nessuno)"
  end

  def remember_session(_session_id) = nil
end
