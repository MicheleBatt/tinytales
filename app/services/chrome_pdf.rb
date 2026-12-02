require "open3"

# Stampa in PDF una pagina HTML con Google Chrome senza finestra: la usano il report dei post (PostsReport)
# e quello delle statistiche di una pagina social (PageStatsReport).
module ChromePdf
  class Error < StandardError; end

  CHROME = ENV.fetch("CHROME_BIN", "google-chrome")
  TIMEOUT = 120

  # Il profilo di Chrome va accanto alla pagina, nella stessa cartella temporanea.
  def self.print(html_path, pdf_path)
    cmd = [ CHROME, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
            "--disable-extensions", "--disable-background-networking", "--allow-file-access-from-files",
            "--user-data-dir=#{File.dirname(html_path)}/profilo-chrome",
            "--no-pdf-header-footer", "--generate-pdf-document-outline", "--print-to-pdf=#{pdf_path}", "file://#{html_path}" ]
    Open3.popen2e(*cmd, pgroup: true) do |stdin, output, wait|
      stdin.close
      reader = Thread.new { output.read }
      unless wait.join(TIMEOUT)
        Process.kill("KILL", -wait.pid) rescue nil
        raise Error, "Chrome ci ha messo più di #{TIMEOUT / 60} minuti a preparare il PDF."
      end
      log = reader.value.to_s
      raise Error, "Chrome non è riuscito a preparare il PDF: #{log.lines.last(2).join.strip}" unless wait.value.success?
    end
  rescue Errno::ENOENT
    raise Error, "Per esportare il PDF serve Google Chrome (#{CHROME}), che non è stato trovato."
  end
end
