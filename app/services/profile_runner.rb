# Claude Code in background per «✦ Analizza il contesto con Claude»: stesso motore e stessi permessi della chat
# (legge contesto, app e memoria; scrive solo nella cartella di lavoro; sito e Facebook con bin/assistant),
# con istruzioni proprie, più tempo, e senza il profilo attuale, perché l'analisi riparta da zero.
class ProfileRunner < AssistantRunner
  INSTRUCTIONS = Rails.root.join("lib/assistant/analisi.md")
  TIMEOUT = 30.minutes

  def command
    super.tap { |cmd| cmd[cmd.index("--max-turns") + 1] = "150" }
  end

  def system_prompt = format(INSTRUCTIONS.read, **prompt_values)

  def include_profile? = false

  # Stessa firma di AssistantRunner#prompt, che run chiama con la storia della chat: qui si parte sempre da zero.
  def prompt(_message = nil, _attachments = [], history: nil)
    <<~TXT
      [Richiesta]
      Analizza il contesto di «#{organization.name}» e scrivi il suo profilo comunicativo in
      #{@conversation.outbox.join(ContextAnalysis::PROFILE_FILE)}, come descritto nelle istruzioni.
    TXT
  end

  private

  def remember_session(_session_id) = nil
end
