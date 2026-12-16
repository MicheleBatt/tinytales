require "json"

# All'avvio del server (config/initializers/pulizia_chat.rb) si cancellano le trascrizioni di Claude Code che l'app non
# userà più: quelle delle chat cancellate e delle esecuzioni finite (proposte, analisi del contesto, musicoteca), più
# vecchie di un giorno. Stanno in ~/.claude/projects (AssistantRunner.claude_projects), una cartella per la cartella da
# cui parte Claude: <id della sessione>.jsonl più, a volte, una cartella <id della sessione>/ con i file della sessione.
#
# Una sessione si tiene se è quella di una chat esistente (claude_session_id) o se è stata toccata nell'ultimo giorno
# (per esempio è in corso). Le altre si cancellano solo dove si è certi che siano dell'app:
# - nelle cartelle delle cartelle di lavoro dell'app (tmp/assistant/<token>, tmp/proposte/<token>, tmp/musicoteca…):
#   tutte; la cartella di una chat cancellata, rimasta senza sessioni, se ne va del tutto;
# - nelle cartelle di contesto delle organizzazioni, che ospitano anche le sessioni di chi usa Claude Code sul computer
#   (per esempio Michele nello stesso progetto): solo le sessioni avviate dall'app, riconosciute dal modo in cui
#   partono (entrypoint «sdk-cli», cioè claude -p) e dal primo messaggio, che l'app scrive sempre con le sue sezioni
#   («[Messaggio]» o «[Richiesta]»). Le sessioni sul computer non si toccano mai.
module ClaudeTranscriptsCleanup
  RETENTION = 1.day
  SESSION_ID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  TOKEN_DIR = /-(assistant|proposte|analisi)-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  APP_MARKERS = [ "[Messaggio]", "[Richiesta]" ].freeze
  HEAD_LINES = 20

  module_function

  # Restituisce le trascrizioni cancellate (con dry_run: true solo quelle che cancellerebbe, senza toccare niente).
  def run!(now: Time.current, dry_run: false)
    root = AssistantRunner.claude_projects
    return [] unless root.directory?

    cutoff = now - RETENTION
    live = AssistantConversation.where.not(claude_session_id: nil).pluck(:claude_session_id).to_set
    app_prefix = AssistantRunner.project_dir_for(Rails.root.join("tmp")).basename.to_s + "-"
    context_dirs = Organization.all.filter_map { |o| o.context_folders.first }
                               .map { |folder| AssistantRunner.project_dir_for(folder).basename.to_s }.uniq

    removed = []
    root.children.select(&:directory?).each do |dir|
      name = dir.basename.to_s
      if name.start_with?(app_prefix)
        # Prima di cancellare, che cancellando la data della cartella cambia.
        young = dir.children.any? { |child| child.mtime >= cutoff }
        removed += clean(dir, live, cutoff, dry_run) { true }
        next if dry_run

        dir.rmtree if name.match?(TOKEN_DIR) && !young && dir.glob("*.jsonl").empty?
      elsif context_dirs.include?(name)
        removed += clean(dir, live, cutoff, dry_run) { |transcript| started_by_app?(transcript) }
      end
    end
    removed
  end

  def clean(dir, live, cutoff, dry_run)
    dir.glob("*.jsonl").select do |transcript|
      id = transcript.basename(".jsonl").to_s
      folder = dir.join(id)
      next false unless id.match?(SESSION_ID) && !live.include?(id)
      next false if transcript.mtime >= cutoff || (folder.directory? && folder.mtime >= cutoff)
      next false unless yield(transcript)
      next true if dry_run

      folder.rmtree if folder.directory?
      transcript.delete
      true
    end
  end

  # Le prime righe della trascrizione: avviata con claude -p e con il primo messaggio scritto dall'app.
  def started_by_app?(transcript)
    entries = File.foreach(transcript).first(HEAD_LINES).filter_map { |line| JSON.parse(line) rescue nil }
    return false unless entries.any? { |entry| entry["entrypoint"] == "sdk-cli" }

    first = entries.find { |entry| entry["type"] == "user" || entry["operation"] == "enqueue" } or return false
    text = first["content"] || first.dig("message", "content")
    text = Array(text).filter_map { |part| part.is_a?(Hash) ? part["text"] : part }.join if text.is_a?(Array)
    text.is_a?(String) && text.lstrip.start_with?("[") && APP_MARKERS.any? { |marker| text.include?(marker) }
  end
end
