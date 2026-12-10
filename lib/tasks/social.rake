require "io/console"

namespace :social do
  namespace :instagram do
    desc "Salva per l'account Instagram di un'organizzazione (ORGANIZZAZIONE=<id o nome>) il token di un utente di sistema " \
         "del portfolio business che possiede la pagina: serve per pubblicare i video su Instagram"
    task token: :environment do
      organization = Organization.lookup!(ENV["ORGANIZZAZIONE"])
      instagram = organization.social_page(:instagram)
      abort "«#{organization.name}» non ha ancora Instagram collegato: esegui prima bin/rails social:facebook:connect" unless instagram&.connected?

      puts "Token dell'utente di sistema per Instagram @#{instagram.url.to_s.chomp('/').split('/').last} di «#{organization.name}»"
      puts "Le istruzioni per ottenerlo sono nel README, sezione «Video su Instagram: il token dell'utente di sistema»."
      token = ask("Token", secret: true)

      client = FacebookGraph::Client.new(token)
      data = client.get("debug_token", input_token: token)["data"]
      abort "Il token non è valido." unless data["is_valid"]
      abort "Questo non è il token di un utente di sistema (è di tipo #{data['type']})." unless data["type"] == "SYSTEM_USER"
      missing = %w[instagram_basic instagram_content_publish instagram_manage_insights] - Array(data["scopes"])
      abort "Al token mancano i permessi #{missing.join(', ')}: rigeneralo selezionandoli." if missing.any?
      puts "Attenzione: il token scade il #{Time.zone.at(data['expires_at']).to_date}: meglio rigenerarlo con scadenza «Mai»." unless data["expires_at"].to_i.zero?
      puts "Attenzione: senza il permesso instagram_manage_contents l'app non potrà togliere i post da Instagram." unless Array(data["scopes"]).include?("instagram_manage_contents")

      account = client.get(instagram.external_id, fields: "username")
      instagram.update!(access_token: token)
      puts "Salvato: Instagram @#{account['username']} ora pubblica anche i video."
    rescue FacebookGraph::Error => error
      abort "Il token non raggiunge l'account Instagram. #{error.message}"
    rescue ActiveRecord::RecordNotFound => error
      abort "Organizzazione non trovata. #{error.message}"
    end
  end

  namespace :facebook do
    desc "Collega la pagina Facebook di un'organizzazione (ORGANIZZAZIONE=<id o nome>, facoltativa se ce n'è una sola): " \
         "chiede App ID, App Secret e un token utente, salva il token della pagina e collega anche l'account Instagram della pagina"
    task connect: :environment do
      page = facebook_page
      puts "Collegamento della pagina «#{page.name}» (#{page.url}) di «#{page.organization.name}»"
      puts "Le istruzioni per ottenere i dati richiesti sono nel README, sezione «Collegare la pagina Facebook»."
      puts

      app_id = ask("App ID")
      app_secret = ask("App Secret", secret: true)
      user_token = ask("Token utente (da Graph API Explorer)", secret: true)

      # 1. Il token utente dura un'ora: lo scambiamo con uno di lunga durata.
      exchange = FacebookGraph::Client.new(nil).get("oauth/access_token",
        grant_type: "fb_exchange_token", client_id: app_id, client_secret: app_secret, fb_exchange_token: user_token)
      long_user_token = exchange.fetch("access_token")

      # 2. Con il token di lunga durata, il token della pagina non scade.
      accounts = FacebookGraph::Client.new(long_user_token).get("me/accounts", fields: "id,name,link,access_token,tasks")
      pages = accounts.fetch("data", [])
      abort "Il tuo account non gestisce nessuna pagina, o il token non ha il permesso pages_show_list." if pages.empty?

      # L'indirizzo può avere il nome utente (facebook.com/nome) o, per le pagine nuove senza nome utente,
      # il numero del profilo (facebook.com/profile.php?id=…). Quel numero di solito non è l'id della pagina nelle
      # Graph API e non compare nemmeno nel suo link (verificato il 10/12/2026: 61597297206058 contro 1549845778204744,
      # link facebook.com/1549845778204744): in quel caso si sceglie dall'elenco.
      uri = URI(page.url)
      url_id = URI.decode_www_form(uri.query.to_s).to_h["id"]
      slug = uri.path.delete("/").downcase
      chosen = pages.find { |p| p["id"] == page.external_id } ||
               (pages.find { |p| p["id"] == url_id || p["link"].to_s.include?(url_id) } if url_id) ||
               (pages.find { |p| p["link"].to_s.downcase.include?(slug) } unless url_id || slug.empty? || slug == "profile.php")
      unless chosen
        puts "Pagine trovate:"
        pages.each_with_index { |p, i| puts "  #{i + 1}. #{p['name']} (#{p['id']})" }
        answer = ask("Numero in elenco (1, 2, …) o id della pagina di «#{page.organization.name}»").strip
        # Si accetta anche l'id fra parentesi: è facile scriverlo al posto del numero in elenco.
        chosen = pages.find { |p| p["id"] == answer } ||
                 (pages[answer.to_i - 1] if answer.match?(/\A\d{1,2}\z/) && answer.to_i.positive?) or
          abort "Scelta non valida: scrivi il numero a sinistra del nome (per esempio 1) oppure l'id fra parentesi."
      end

      missing = %w[CREATE_CONTENT MANAGE] - Array(chosen["tasks"])
      puts "Attenzione: sulla pagina ti mancano i permessi #{missing.join(', ')}." if missing.any?

      page.update!(external_id: chosen.fetch("id"), access_token: chosen.fetch("access_token"))
      puts
      puts "Collegata: #{chosen['name']} (id #{chosen['id']}). Verifica con: bin/rails social:facebook:check"
      connect_instagram(page)
    rescue FacebookGraph::Error => error
      abort "Collegamento non riuscito. #{error.message}"
    end

    desc "Controlla che il token della pagina Facebook di un'organizzazione funzioni (ORGANIZZAZIONE=<id o nome>)"
    task check: :environment do
      page = facebook_page
      abort "La pagina non è collegata: esegui bin/rails social:facebook:connect" unless page.connected?

      info = FacebookGraph::Client.new(page.access_token).get(page.external_id, fields: "name,link,followers_count")
      puts "OK: #{info['name']} · #{info['link']} · follower: #{info['followers_count'] || '?'}"

      instagram = page.organization.social_page(:instagram)
      if instagram&.connected?
        info = FacebookGraph::Client.new(instagram.access_token).get(instagram.external_id, fields: "username,followers_count,media_count")
        puts "OK: Instagram @#{info['username']} · follower: #{info['followers_count'] || '?'} · post: #{info['media_count'] || '?'}"
      end
    rescue FacebookGraph::Error => error
      abort "Il token non funziona. #{error.message}"
    end

    # La pagina Facebook dell'organizzazione indicata con ORGANIZZAZIONE=<id o nome>.
    def facebook_page
      organization = Organization.lookup!(ENV["ORGANIZZAZIONE"])
      organization.social_page(:facebook) or abort "«#{organization.name}» non ha una pagina Facebook registrata nell'app."
    rescue ActiveRecord::RecordNotFound => e
      abort "Organizzazione non trovata. #{e.message}"
    end

    # L'account Instagram professionale collegato alla pagina Facebook: si pubblica con lo stesso token della pagina
    # (servono i permessi instagram_basic, instagram_content_publish, instagram_manage_insights e
    # instagram_manage_contents). Se l'app non ha ancora la pagina Instagram dell'organizzazione, la crea.
    def connect_instagram(page)
      account = FacebookGraph::Client.new(page.access_token)
                                     .get(page.external_id, fields: "instagram_business_account{id,username,name}")["instagram_business_account"]
      unless account
        puts "Nessun account Instagram collegato alla pagina (o il token non ha i permessi di Instagram): Instagram non è collegato."
        return
      end

      instagram = page.organization.social_page(:instagram) || page.organization.social_pages.new(platform: "instagram")
      # Il token dell'utente di sistema (social:instagram:token) non si sostituisce con quello della pagina: senza,
      # i video su Instagram non passano.
      keep = instagram.external_id == account["id"] && system_user_token?(instagram.access_token)
      instagram.update!(name: instagram.name.presence || account["name"].presence || account["username"],
                        url: "https://www.instagram.com/#{account['username']}/",
                        external_id: account.fetch("id"), access_token: keep ? instagram.access_token : page.access_token)
      puts "Collegato anche Instagram: @#{account['username']} (id #{account['id']})."
      puts "Instagram tiene il token dell'utente di sistema (per i video)." if keep
    rescue FacebookGraph::Error, ActiveRecord::RecordInvalid => error
      puts "Instagram non collegato: #{error.message}"
    end

    # Il token è di un utente di sistema di un portfolio business, valido?
    def system_user_token?(token)
      return false if token.blank?

      data = FacebookGraph::Client.new(token).get("debug_token", input_token: token)["data"]
      data["type"] == "SYSTEM_USER" && data["is_valid"]
    rescue FacebookGraph::Error
      false
    end

    def ask(label, secret: false)
      print "#{label}: "
      value = secret ? $stdin.noecho(&:gets).tap { puts } : $stdin.gets
      value.to_s.strip.presence or abort "#{label} mancante."
    end
  end
end
