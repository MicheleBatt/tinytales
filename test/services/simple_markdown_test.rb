require "test_helper"

class SimpleMarkdownTest < ActiveSupport::TestCase
  test "una riga rientrata dopo una voce d'elenco la continua; una riga non rientrata è un paragrafo nuovo" do
    html = SimpleMarkdown.to_html(<<~MD)
      - **Prima voce:** comincia qui
        e continua qui.
        - sotto-voce
      - Seconda voce
      Un paragrafo dopo l'elenco.
    MD
    assert_equal "<ul><li><strong>Prima voce:</strong> comincia qui e continua qui.</li><li>sotto-voce</li>" \
                 "<li>Seconda voce</li></ul><p>Un paragrafo dopo l&#39;elenco.</p>", html
  end

  test "l'HTML scritto nel testo resta testo" do
    assert_equal "<p>&lt;script&gt;x&lt;/script&gt; <code>a</code></p>", SimpleMarkdown.to_html("<script>x</script> `a`")
  end
end
