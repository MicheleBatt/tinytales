# Backup e ripristino completi dell'app: database e file di Active Storage insieme (AppBackup, AppRestore).
# I backup giornalieri li fa il server da solo.
namespace :backup do
  desc "Fa subito un backup completo (database e file) in backup/ (o in BACKUP_PATH) e tiene gli ultimi 14"
  task create: :environment do
    result = AppBackup.new.call
    manifest = result.manifest
    puts "Backup fatto: #{result.path}"
    puts "  database #{ActiveSupport::NumberHelper.number_to_human_size(manifest['database_size'])}, " \
         "#{manifest['storage_files']} file (#{ActiveSupport::NumberHelper.number_to_human_size(manifest['storage_size'])})"
    puts "  Attenzione: #{manifest['missing_files'].size} file di record mancano già nello storage." if manifest["missing_files"].any?
    puts "  Tolti i backup più vecchi: #{result.removed.map(&:basename).join(', ')}." if result.removed.any?
  rescue AppBackup::Error => error
    abort "Backup non riuscito: #{error.message}"
  end

  desc "Elenca i backup presenti, dal più recente"
  task list: :environment do
    backups = AppBackup.list
    abort "Nessun backup in #{AppBackup.folder}." if backups.empty?
    puts "Backup in #{AppBackup.folder}:"
    backups.each do |path|
      manifest = JSON.parse(path.join(AppBackup::MANIFEST).read)
      puts "  #{path.basename}  database #{ActiveSupport::NumberHelper.number_to_human_size(manifest['database_size']).rjust(9)}  " \
           "#{manifest['storage_files'].to_s.rjust(5)} file  commit #{manifest['git_commit'] || '?'}"
    end
  end

  desc "Ripristina database e file da un backup (BACKUP=<nome>, altrimenti il più recente), a server fermo: " \
       "chiede conferma (o CONFERMA=ripristina) e prima salva lo stato attuale"
  task restore: :environment do
    backup = ENV["BACKUP"].present? ? AppBackup.folder.join(File.basename(ENV["BACKUP"])) : AppBackup.list.first
    abort "Nessun backup in #{AppBackup.folder}." unless backup
    abort "Backup non trovato: #{backup}. Quelli presenti: bin/rails backup:list" unless backup.directory?

    pid_file = Rails.root.join("tmp/pids/server.pid")
    if pid_file.exist? && (Process.kill(0, pid_file.read.to_i) rescue false)
      abort "Il server dell'app è acceso (pid #{pid_file.read.strip}): fermalo prima di ripristinare."
    end

    manifest = JSON.parse(backup.join(AppBackup::MANIFEST).read)
    puts "Ripristino da #{backup.basename}: backup del #{Time.zone.parse(manifest['created_at']).strftime('%d/%m/%Y %H:%M')}, " \
         "commit #{manifest['git_commit'] || '?'}, #{manifest['blobs']} file di record."
    puts "Sostituisce TUTTO il database #{ActiveRecord::Base.connection_db_config.database} e la cartella #{AppBackup.storage_root}."
    confirmation = ENV["CONFERMA"] || (print("Per procedere scrivi «ripristina»: ") || $stdin.gets.to_s.strip)
    abort "Ripristino annullato." unless confirmation == "ripristina"

    result = AppRestore.new(backup).call
    puts "Ripristino completato."
    puts "  Lo stato di prima è salvato in #{result.safety}: per tornare indietro, BACKUP=#{result.safety.basename}." if result.safety
    puts "  Ora: bin/rails db:migrate (se il codice è più nuovo del backup), poi riavvia il server."
    puts "  I token dei social funzionano solo con lo stesso config/master.key del momento del backup."
  rescue AppBackup::Error => error
    abort "Ripristino non riuscito: #{error.message}"
  end
end
