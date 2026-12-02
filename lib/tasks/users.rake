require "io/console"

# Gli utenti di TinyTales si gestiscono da terminale: dalla pagina d'accesso non ci si registra
# e la password non si recupera per email.
namespace :users do
  desc "Crea un utente: chiede nome, cognome, email e password (la password non compare a schermo)"
  task create: :environment do
    user = User.new(first_name: user_ask("Nome"), last_name: user_ask("Cognome"), email: user_ask("Email"))
    user.password, user.password_confirmation = user_ask_password
    user.role = "admin" if user_ask("Amministratore? (s/N)", required: false).to_s.downcase.start_with?("s")
    if user.save
      puts "Creato: #{user.full_name} <#{user.email}>#{' (amministratore)' if user.admin?}."
      puts user.admin? ? "Può entrare da /accesso/entra." :
                         "Potrà entrare quando un editor o un amministratore lo aggiungerà a un'organizzazione (scheda dell'organizzazione, «Membri»)."
    else
      abort "Utente non creato: #{user.errors.full_messages.to_sentence}."
    end
  end

  desc "Cambia email e password di un utente (EMAIL=<email attuale>): chiede la nuova email (invio per lasciarla) e la nuova password"
  task password: :environment do
    user = User.find_by(email: ENV.fetch("EMAIL", "").strip.downcase) or
      abort "Nessun utente con l'email «#{ENV['EMAIL']}». Utenti: #{User.by_name.map { |u| "#{u.full_name} <#{u.email}>" }.join(', ')}."
    puts "Utente: #{user.full_name} <#{user.email}>"
    email = user_ask("Nuova email (invio per lasciare #{user.email})", required: false)
    user.email = email if email
    user.password, user.password_confirmation = user_ask_password
    if user.save
      puts "Fatto: #{user.full_name} entra con #{user.email} e la nuova password."
    else
      abort "Non salvato: #{user.errors.full_messages.to_sentence}."
    end
  end

  desc "Rende amministratore un utente (EMAIL=<email>); con TOGLI=1 gli toglie il ruolo"
  task admin: :environment do
    user = User.find_by(email: ENV.fetch("EMAIL", "").strip.downcase) or abort "Nessun utente con l'email «#{ENV['EMAIL']}»."
    user.update!(role: ENV["TOGLI"].present? ? nil : "admin")
    puts "#{user.full_name} #{user.admin? ? 'ora è amministratore' : 'non è più amministratore'}."
  end

  desc "Elenco degli utenti, con ruolo e organizzazioni"
  task list: :environment do
    User.by_name.includes(memberships: :organization).each do |u|
      groups = u.memberships.map { |m| "#{m.organization.name} (#{m.role_label.downcase})" }
      puts "#{u.id} · #{u.full_name} <#{u.email}>#{' · amministratore' if u.admin?} · " \
           "#{groups.join(', ').presence || 'nessuna organizzazione'} · #{u.posts.count} post"
    end
  end

  def user_ask(label, secret: false, required: true)
    print "#{label}: "
    # Senza terminale (per esempio con i dati passati da un file) la password si legge così com'è.
    value = secret && $stdin.tty? ? $stdin.noecho(&:gets).tap { puts } : $stdin.gets
    value = value.to_s.strip.presence
    abort "#{label}: valore mancante." if required && value.nil?
    value
  end

  def user_ask_password
    password = user_ask("Password (almeno #{User.password_length.min} caratteri)", secret: true)
    confirmation = user_ask("Ripeti la password", secret: true)
    [ password, confirmation ]
  end
end
