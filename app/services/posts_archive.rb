# L'archivio zip dei post di un'organizzazione: tutto quello che serve per ricrearli da zero in TinyTales.
#
# «⤓ Esporta ZIP» nell'elenco dei post scrive l'archivio dei post filtrati (Exporter); «⤒ Importa» lo rilegge
# e li ricrea (Importer). L'importazione accetta solo archivi fatti così:
#
#   manifest.json                       formato, versione, organizzazione, filtri, ordine e cartelle dei post
#   LEGGIMI.txt                         la stessa struttura spiegata a parole
#   001-2026-12-22-auguri-di-natale/    una cartella per post, numerata nell'ordine dell'elenco
#     post.json                         dati del post, autore, file, pagine social con le statistiche
#     file/01-locandina.jpg             immagini e video, nell'ordine in cui escono sul social
#     chat/conversazione.json           la chat con Claude: messaggi e file di ciascuno
#     chat/file/003-01-grafica.jpg      i file della chat (allegati della persona e creati da Claude), per messaggio
#     chat/trascrizione-claude.jsonl    la sessione di Claude Code, per riprendere la chat da dove era
module PostsArchive
  FORMAT = "tinytales-post"
  VERSION = 1

  class Error < StandardError; end

  # Le date con i microsecondi, così una nuova esportazione dei post importati è identica alla prima.
  def self.time(value) = value&.utc&.iso8601(6)

  class Exporter
    def initialize(posts, organization:, filters: [], sort: nil, now: Time.current)
      @posts = posts
      @organization = organization
      @filters = filters
      @sort = sort
      @now = now
    end

    # Scrive l'archivio nel file indicato (che non deve esistere) e restituisce il numero di post.
    def write(path)
      folders = []
      Zip::File.open(path.to_s, create: true) do |zip|
        @posts.each_with_index do |post, index|
          folder = folder_name(post, index)
          folders << folder
          write_post(zip, folder, post)
        end
        zip.get_output_stream("manifest.json") { |out| out.write(JSON.pretty_generate(manifest(folders))) }
        zip.get_output_stream("LEGGIMI.txt") { |out| out.write(readme(folders.size)) }
      end
      folders.size
    end

    private

    def manifest(folders)
      { "format" => FORMAT, "version" => VERSION, "exported_at" => PostsArchive.time(@now),
        "organization" => { "id" => @organization.id, "name" => @organization.name },
        "filters" => @filters, "sort" => @sort, "posts" => folders }
    end

    # Il numero (l'ordine dell'elenco), la data e il titolo: le cartelle si leggono già nell'ordine giusto.
    def folder_name(post, index)
      date = post.publish_at ? post.publish_at.in_time_zone.to_date.iso8601 : "senza-data"
      title = I18n.transliterate(post.title.to_s).parameterize.first(50).delete_suffix("-").presence || "post"
      format("%03d-%s-%s", index + 1, date, title)
    end

    def write_post(zip, folder, post)
      media = post.ordered_media.each_with_index.map do |file, index|
        name = "file/#{format('%02d', index + 1)}-#{safe_name(file.filename.to_s)}"
        add_blob(zip, "#{folder}/#{name}", file.blob)
        blob_data(file.blob).merge("file" => name)
      end
      positions = post.ordered_media.each_with_index.to_h { |file, index| [ file.blob_id, index ] }
      conversation = post.assistant_conversation
      write_conversation(zip, folder, conversation) if conversation

      data = {
        "original_id" => post.id,
        "kind" => post.kind, "title" => post.title, "body" => post.body, "notes" => post.notes,
        "status" => post.status, "origin" => post.origin,
        "publish_at" => PostsArchive.time(post.publish_at),
        "removed_from_social_at" => PostsArchive.time(post.removed_from_social_at),
        "created_at" => PostsArchive.time(post.created_at), "updated_at" => PostsArchive.time(post.updated_at),
        "author" => post.user && { "email" => post.user.email, "first_name" => post.user.first_name, "last_name" => post.user.last_name },
        "media" => media,
        "publications" => post.publications.includes(:social_page, :metrics).map { |publication| publication_data(publication, positions) },
        "conversation" => conversation ? "chat/conversazione.json" : nil
      }
      zip.get_output_stream("#{folder}/post.json") { |out| out.write(JSON.pretty_generate(data)) }
    end

    def publication_data(publication, positions)
      page = publication.social_page
      { "platform" => page.platform, "page_name" => page.name, "page_url" => page.url, "page_external_id" => page.external_id,
        "remote_id" => publication.remote_id, "remote_kind" => publication.remote_kind,
        "remote_media_ids" => publication.remote_media_ids, "remote_post_id" => publication.remote_post_id,
        "synced_at" => PostsArchive.time(publication.synced_at), "sync_error" => publication.sync_error,
        # Le posizioni (da 0) dei file del post, nell'ordine in cui il social li ha ricevuti l'ultima volta.
        "synced_media" => publication.synced_media_order.filter_map { |blob_id| positions[blob_id] },
        "created_at" => PostsArchive.time(publication.created_at),
        "metrics" => publication.metrics.sort_by(&:measured_on).map do |metric|
          { "measured_at" => PostsArchive.time(metric.measured_at), "remote_id" => metric.remote_id,
            "total_views" => metric.total_views, "total_reach" => metric.total_reach,
            "total_reactions" => metric.total_reactions, "total_shares" => metric.total_shares,
            "reactions_by_type" => metric.reactions_by_type }
        end }
    end

    def write_conversation(zip, folder, conversation)
      messages = conversation.messages.includes(files_attachments: :blob).each_with_index.map do |message, index|
        used = Set.new
        files = message.files.sort_by(&:id).map do |file|
          name = unique("chat/file/#{format('%03d', index + 1)}-#{safe_name(file.filename.to_s)}", used)
          add_blob(zip, "#{folder}/#{name}", file.blob)
          blob_data(file.blob).merge("file" => name, "created_at" => PostsArchive.time(file.created_at))
        end
        { "role" => message.role, "content" => message.content, "attachments" => message.attachments,
          "created_at" => PostsArchive.time(message.created_at), "updated_at" => PostsArchive.time(message.updated_at),
          "files" => files }
      end

      transcript = AssistantRunner.transcript_path(conversation)
      transcript = nil unless transcript&.file?
      zip.add("#{folder}/chat/trascrizione-claude.jsonl", transcript.to_s) if transcript

      data = { "token" => conversation.token, "claude_session_id" => conversation.claude_session_id,
               "created_at" => PostsArchive.time(conversation.created_at), "updated_at" => PostsArchive.time(conversation.updated_at),
               "transcript" => transcript ? "chat/trascrizione-claude.jsonl" : nil, "messages" => messages }
      zip.get_output_stream("#{folder}/chat/conversazione.json") { |out| out.write(JSON.pretty_generate(data)) }
    end

    def blob_data(blob)
      { "filename" => blob.filename.to_s, "content_type" => blob.content_type, "byte_size" => blob.byte_size, "checksum" => blob.checksum }
    end

    def add_blob(zip, name, blob)
      zip.get_output_stream(name) { |out| blob.download { |chunk| out.write(chunk) } }
    end

    # Il nome originale del file, senza caratteri che darebbero fastidio nelle cartelle.
    def safe_name(name)
      base = File.basename(name, ".*").unicode_normalize(:nfc).gsub(/[^\p{L}\p{N}_.-]+/, "_").squeeze("_").first(80)
      "#{base.presence || 'file'}#{File.extname(name).downcase.gsub(/[^a-z0-9.]/, '')}"
    end

    def unique(name, used)
      candidate = name
      counter = 1
      candidate = name.sub(/(\.[^.\/]*)?\z/) { "-#{counter += 1}#{Regexp.last_match(1)}" } while used.include?(candidate)
      used << candidate
      candidate
    end

    def readme(count)
      <<~TEXT
        Archivio dei post di «#{@organization.name}», esportato da TinyTales il #{I18n.l(@now.to_date, format: :long)}.
        Contiene #{count == 1 ? '1 post' : "#{count} post"}#{@filters.any? ? ", scelti con i filtri: #{@filters.join('; ')}" : ''}.

        Si reimporta con «⤒ Importa» nell'elenco dei post dell'app: l'archivio va caricato così com'è,
        senza cambiarne il contenuto.

        Una cartella per post, numerata nell'ordine dell'elenco al momento dell'esportazione:
        - post.json: titolo, testo, note, stato, date, autore, pagine social e statistiche;
        - file/: le immagini e i video del post, nell'ordine in cui escono sul social;
        - chat/conversazione.json: la chat con Claude, messaggio per messaggio;
        - chat/file/: i file della chat (allegati e immagini o video creati da Claude), con il numero del messaggio;
        - chat/trascrizione-claude.jsonl: la sessione di Claude Code, per riprendere la chat da dove era.
      TEXT
    end
  end

  # Ricrea nell'organizzazione i post di un archivio fatto da Exporter. Tutto o niente: se qualcosa non va,
  # non viene creato nessun post. I post già presenti (stesso titolo, testo e data) si saltano.
  class Importer
    Result = Data.define(:created, :skipped, :warnings)

    MAX_ENTRIES = 50_000
    MAX_TOTAL_SIZE = 20.gigabytes
    MAX_JSON_SIZE = 50.megabytes
    FOLDER = /\A\d{3,}-[a-z0-9-]+\z/

    def initialize(path, organization:, user:, now: Time.current)
      @path = path.to_s
      @organization = organization
      @user = user
      @now = now
      @warnings = []
      @tempfiles = []
      @transcripts = []
    end

    def run
      Zip::File.open(@path) do |zip|
        @zip = zip
        check_sizes!
        folders = read_manifest
        entries = folders.map { |folder| [ folder, read_json("#{folder}/post.json") ] }
        entries.each { |folder, data| validate_post!(folder, data) }

        created = skipped = 0
        ApplicationRecord.transaction do
          entries.each do |folder, data|
            if duplicate?(data)
              skipped += 1
            else
              import_post(folder, data)
              created += 1
            end
          end
        end
        @transcripts.each { |source, target| restore_transcript(source, target) }
        Result.new(created:, skipped:, warnings: @warnings.uniq)
      end
    rescue Zip::Error
      raise Error, "il file non è un archivio zip valido."
    ensure
      @tempfiles.each(&:close!)
    end

    private

    def check_sizes!
      raise Error, "l'archivio contiene troppi file." if @zip.size > MAX_ENTRIES
      raise Error, "l'archivio è troppo grande." if @zip.sum(&:size) > MAX_TOTAL_SIZE
    end

    def read_manifest
      manifest = read_json("manifest.json") if @zip.find_entry("manifest.json")
      unless manifest.is_a?(Hash) && manifest["format"] == FORMAT
        raise Error, "non è un archivio di post esportato da TinyTales (manca manifest.json o non è quello giusto)."
      end
      raise Error, "l'archivio è di una versione più recente dell'app: aggiornala prima di importarlo." if manifest["version"].to_i > VERSION
      raise Error, "versione dell'archivio non riconosciuta." unless manifest["version"].to_i >= 1

      folders = manifest["posts"]
      unless folders.is_a?(Array) && folders.all? { |folder| folder.is_a?(String) && folder.match?(FOLDER) } && folders.uniq.size == folders.size
        raise Error, "l'elenco dei post in manifest.json non è valido."
      end
      folders
    end

    def entry!(name)
      @zip.find_entry(name) or raise Error, "nell'archivio manca «#{name}»."
    end

    def read_json(name)
      entry = entry!(name)
      raise Error, "«#{name}» è troppo grande." if entry.size > MAX_JSON_SIZE

      JSON.parse(entry.get_input_stream.read.force_encoding(Encoding::UTF_8))
    rescue JSON::ParserError
      raise Error, "«#{name}» non è un file JSON valido."
    end

    # Il file di un post: si copia in un file temporaneo, perché Active Storage lo legge due volte (impronta e salvataggio).
    def extract(folder, name)
      raise Error, "«#{folder}»: percorso di file non valido." unless name.is_a?(String) && name.match?(%r{\A(file|chat/file)/[^/]+\z})

      entry = entry!("#{folder}/#{name}")
      Tempfile.new([ "archivio", File.extname(name) ], binmode: true).tap do |file|
        @tempfiles << file
        IO.copy_stream(entry.get_input_stream, file)
        file.rewind
      end
    end

    def validate_post!(folder, data)
      problem = ->(text) { raise Error, "«#{folder}/post.json»: #{text}." }
      problem.("non è un post") unless data.is_a?(Hash)
      problem.("manca il titolo") unless data["title"].is_a?(String) && data["title"].present?
      problem.("stato non valido") unless Post.statuses.key?(data["status"])
      problem.("origine non valida") unless Post::ORIGINS.include?(data["origin"])
      # Gli archivi fatti prima delle storie non dicono il tipo: sono post.
      problem.("tipo non valido") unless data["kind"].nil? || Post::KINDS.key?(data["kind"])
      %w[publish_at removed_from_social_at created_at updated_at].each do |field|
        problem.("data «#{field}» non valida") if data[field].present? && !parse_time(data[field])
      end
      problem.("elenco dei file non valido") unless data["media"].is_a?(Array) && data["media"].all? { |file| file.is_a?(Hash) && file["file"].is_a?(String) }
      problem.("elenco delle pagine social non valido") unless data["publications"].nil? || data["publications"].is_a?(Array)
      data["media"].each { |file| entry!("#{folder}/#{file['file']}") }
      return unless data["conversation"]

      problem.("chat non valida") unless data["conversation"] == "chat/conversazione.json"
      chat = read_json("#{folder}/chat/conversazione.json")
      unless chat.is_a?(Hash) && chat["messages"].is_a?(Array) &&
             chat["messages"].all? { |m| m.is_a?(Hash) && %w[user assistant].include?(m["role"]) && Array(m["files"]).all?(Hash) }
        raise Error, "«#{folder}/chat/conversazione.json» non è una chat valida."
      end
      chat["messages"].each { |m| Array(m["files"]).each { |file| entry!("#{folder}/#{file['file']}") } }
      data["chat"] = chat
    end

    def parse_time(value)
      Time.iso8601(value.to_s).in_time_zone
    rescue ArgumentError
      nil
    end

    # Già nell'organizzazione: stesso titolo, stesso testo e stessa data (per esempio reimportando lo stesso archivio).
    def duplicate?(data)
      @organization.posts.where(title: data["title"], body: data["body"].to_s, publish_at: parse_time(data["publish_at"])).exists?
    end

    def import_post(folder, data)
      publications = Array(data["publications"]).filter_map { |item| plan_publication(item, data["title"]) }
      status = data["status"]
      publish_at = parse_time(data["publish_at"])
      # Programmato sul social: lo resta solo se il collegamento con il social torna e la data è ancora futura.
      if status == "scheduled"
        linked = publications.any? { |plan| plan[:attributes][:remote_id].present? }
        status = if !linked then "draft" elsif publish_at <= @now then "published" else "scheduled" end
        @warnings << "«#{data['title']}» era programmato ma non è più collegato al social: è tornato bozza." unless linked
      end

      post = @organization.posts.new(
        kind: data["kind"] || "post",
        title: data["title"], body: data["body"].to_s, notes: data["notes"].presence, status:, origin: data["origin"],
        publish_at:, removed_from_social_at: parse_time(data["removed_from_social_at"]),
        created_at: parse_time(data["created_at"]), updated_at: parse_time(data["updated_at"]),
        user: data["origin"] == "tinytales" ? author(data["author"]) : nil
      )
      post.media = data["media"].map do |file|
        { io: extract(folder, file["file"]), filename: file["filename"].presence || File.basename(file["file"]),
          content_type: file["content_type"].presence }.compact
      end
      post.save!(validate: false) if post.valid? || only_schedule_errors?(post)
      raise ActiveRecord::RecordInvalid, post unless post.persisted?

      # Da una copia del post: reload sul post stesso annullerebbe il caricamento dei file, che Active Storage fa dopo il commit.
      blob_ids = Post.find(post.id).ordered_media.map(&:blob_id)
      publications.each { |plan| create_publication(post, plan, blob_ids) }
      import_conversation(folder, post, data["chat"]) if data["chat"]
      post.update_columns(updated_at: post.updated_at) # le pubblicazioni e la chat non cambiano la data del post
    rescue ActiveRecord::RecordInvalid => error
      raise Error, "«#{folder}»: il post non è valido (#{error.record.errors.full_messages.to_sentence})."
    end

    # La data di un programmato è già controllata sopra: qui non deve bloccare un post importato.
    def only_schedule_errors?(post)
      post.errors.attribute_names == [ :publish_at ] && post.scheduled? && post.publish_at.present?
    end

    # L'autore, se è ancora un membro dell'organizzazione; altrimenti chi importa.
    def author(data)
      email = data.is_a?(Hash) ? data["email"].to_s.downcase : ""
      (@organization.members.find_by(email:) if email.present?) || @user
    end

    # La pagina social dell'organizzazione corrispondente: stesso id sul social, altrimenti l'unica di quella piattaforma.
    def plan_publication(item, title)
      return unless item.is_a?(Hash)

      pages = @organization.social_pages.where(platform: item["platform"].to_s)
      page = pages.find_by(external_id: item["page_external_id"].presence) if item["page_external_id"].present?
      page ||= pages.first if pages.one?
      unless page
        @warnings << "«#{title}»: nessuna pagina #{item['platform']} corrispondente in questa organizzazione, collegamento tralasciato."
        return
      end

      attributes = { remote_id: item["remote_id"].presence, remote_kind: item["remote_kind"].presence,
                     remote_media_ids: Array(item["remote_media_ids"]).map(&:to_s), remote_post_id: item["remote_post_id"].presence,
                     synced_at: parse_time(item["synced_at"]), sync_error: item["sync_error"].presence,
                     created_at: parse_time(item["created_at"]) }.compact
      # Un post del social già collegato a un altro post dell'app non si collega due volte (eliminarne uno lo toglierebbe
      # dal social anche per l'altro): il post si importa, ma senza il collegamento.
      if attributes[:remote_id] && Publication.where(remote_id: attributes[:remote_id]).exists?
        @warnings << "«#{title}»: il post sul social è già collegato a un altro post dell'app, collegamento tralasciato."
        attributes.except!(:remote_id, :remote_kind, :remote_media_ids, :remote_post_id, :synced_at)
        attributes[:remote_media_ids] = []
      end
      { page:, attributes:, synced_media: Array(item["synced_media"]), metrics: attributes[:remote_id] ? Array(item["metrics"]) : [] }
    end

    def create_publication(post, plan, blob_ids)
      synced = plan[:synced_media].filter_map { |index| blob_ids[index.to_i] if index.to_s.match?(/\A\d+\z/) }
      publication = post.publications.create!(social_page: plan[:page], **plan[:attributes], synced_media_order: synced)
      plan[:metrics].each do |metric|
        next unless metric.is_a?(Hash) && (measured_at = parse_time(metric["measured_at"]))

        publication.metrics.create!(measured_at:, remote_id: metric["remote_id"].to_s.presence || publication.remote_id,
                                    total_views: metric["total_views"].to_i, total_reach: metric["total_reach"].to_i,
                                    total_reactions: metric["total_reactions"], total_shares: metric["total_shares"],
                                    reactions_by_type: metric["reactions_by_type"].is_a?(Hash) ? metric["reactions_by_type"] : {})
      end
    end

    # La chat, con un indirizzo nuovo (il token); la sessione di Claude si riprende se l'archivio ne ha la trascrizione.
    def import_conversation(folder, post, chat)
      session_id = chat["claude_session_id"].to_s
      transcript = chat["transcript"] == "chat/trascrizione-claude.jsonl" && @zip.find_entry("#{folder}/chat/trascrizione-claude.jsonl")
      # Una sessione ancora usata da un'altra chat dell'app non si condivide: questa riparte con una sessione nuova,
      # e Claude riceve la storia della chat dal database (come per una sessione persa).
      transcript = nil if AssistantConversation.where(claude_session_id: session_id).exists?
      conversation = @organization.assistant_conversations.create!(
        post:, token: SecureRandom.uuid, created_at: parse_time(chat["created_at"]),
        claude_session_id: (session_id if transcript && session_id.match?(/\A[0-9a-f-]{36}\z/))
      )
      chat["messages"].each do |item|
        message = conversation.messages.create!(role: item["role"], content: item["content"].to_s,
                                                attachments: item["attachments"].is_a?(Array) ? item["attachments"] : [],
                                                created_at: parse_time(item["created_at"]), updated_at: parse_time(item["updated_at"]))
        Array(item["files"]).each do |file|
          message.files.attach(io: extract(folder, file["file"]), filename: file["filename"].presence || File.basename(file["file"]),
                               content_type: file["content_type"].presence)
        end
      end
      conversation.update_columns(updated_at: parse_time(chat["updated_at"]) || @now)
      return unless conversation.claude_session_id

      target = AssistantRunner.transcript_path(conversation)
      @transcripts << [ extract_transcript(transcript), target ] if target
    end

    def extract_transcript(entry)
      Tempfile.new([ "trascrizione", ".jsonl" ], binmode: true).tap do |file|
        @tempfiles << file
        IO.copy_stream(entry.get_input_stream, file)
        file.flush
      end
    end

    # Dopo il salvataggio dei post: la trascrizione torna dove Claude Code la cerca. Se c'è già (stessa sessione), resta.
    def restore_transcript(source, target)
      return if target.exist?

      target.dirname.mkpath
      FileUtils.cp(source.path, target)
    end
  end
end
