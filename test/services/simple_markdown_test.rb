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

  test "un blocco fra ``` resta com'è, con gli a capo e senza interpretare niente" do
    html = SimpleMarkdown.to_html("Ricetta:\n```json\n{\n  \"a\": \"<b>**x**</b>\"\n}\n```\nFine.")
    assert_equal "<p>Ricetta:</p><pre><code>{\n  &quot;a&quot;: &quot;&lt;b&gt;**x**&lt;/b&gt;&quot;\n}</code></pre><p>Fine.</p>", html
  end

  test "un grassetto che va a capo resta un grassetto, nei paragrafi e negli elenchi" do
    assert_equal "<p>Prima <strong>molto importante</strong> dopo.</p>", SimpleMarkdown.to_html("Prima **molto\nimportante** dopo.")
    assert_equal "<ul><li>Voce <strong>che va a capo</strong>.</li></ul>", SimpleMarkdown.to_html("- Voce **che va\n  a capo**.")
  end
end
