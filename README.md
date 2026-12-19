# TinyTales

*Piccole storie della scuola, pronte per i social.*

App Rails, da usare in locale, per gestire i post delle pagine social della
Scuola dell'Infanzia Santa Maria Goretti di Creola: oggi la pagina Facebook, domani anche altre.

## Avvio

```bash
cd ~/Progetti/tinytales
bin/rails server -p 4500
```

Poi aprire http://localhost:4500

La prima volta, su una macchina nuova:

```bash
bin/rails db:prepare   # crea il database PostgreSQL e la pagina Facebook
```

**Attenzione:** nella shell di questa macchina è impostata una variabile `DATABASE` (per un altro progetto)
che fa fallire alcuni comandi di Rails, come `active_storage:install`, con «Invalid DATABASE provided».
In quel caso: `env -u DATABASE bin/rails …`.

## Utenti e accesso

L'app è riservata: si entra da http://localhost:4500/accesso/entra con email e password (gemma Devise).
Non ci si registra dal sito e la password non si recupera per email: gli utenti li gestiscono gli amministratori
nell'area «Utenti» (menu con il proprio nome, in alto a destra: dati, password e organizzazioni), oppure da terminale:

```bash
env -u DATABASE bin/rails users:create                    # nuovo utente: chiede nome, cognome, email e password
env -u DATABASE bin/rails users:password EMAIL=<email>    # cambia email (facoltativo) e password di un utente
env -u DATABASE bin/rails users:list                      # elenco degli utenti, con ruolo e organizzazioni
env -u DATABASE bin/rails users:admin EMAIL=<email>       # rende amministratore (TOGLI=1 per togliere il ruolo)
```

**Chi può fare cosa** (permessi con la gemma cancancan, tutti in `app/models/ability.rb`):
- **amministratore** (`users.role = "admin"`): massimi privilegi, su tutte le risorse, anche delle organizzazioni di cui
  non è membro. Solo lui vede l'elenco di tutte le organizzazioni e l'area «Utenti», crea ed elimina le organizzazioni
  e gestisce gli utenti;
- **editor** di un'organizzazione: lettura e scrittura su quell'organizzazione. Ne modifica le impostazioni (dati,
  contesto, pagine social, analisi del contesto), ne crea, modifica e cancella post e brani (anche con Claude),
  ne aggiunge e toglie i membri e ne cambia i ruoli (tranne il proprio);
- **ospite** di un'organizzazione: solo lettura. Vede post, musicoteca, report PDF, informazioni e membri.

Chi non è amministratore non vede niente delle organizzazioni a cui non appartiene, nemmeno che esistono:
quelle pagine, come l'elenco di tutte le organizzazioni e l'area «Utenti», per lui rispondono «pagina non trovata».

Si entra solo da amministratore o da membro di almeno un'organizzazione: un utente appena creato entra quando
qualcuno lo aggiunge ai membri (nell'area «Utenti», o dalla scheda dell'organizzazione, «Aggiungi un membro»). Dopo l'accesso si arriva ai post della prima organizzazione di cui si fa parte,
o all'elenco delle organizzazioni.

La password (almeno 10 caratteri) non compare mentre la scrivi e nel database è salvata solo cifrata.
Ogni post ricorda l'utente che l'ha creato, anche quando l'ha preparato Claude: è chi l'ha creato o approvato nell'app.

## Dati

Database PostgreSQL `tinytales_development`, sul server locale con l'utente di sistema.

- **posts**: titolo, testo (`body`), data e ora di pubblicazione (`publish_at`, facoltativa nelle bozze),
  stato (`draft`, `scheduled`, `published`) e note interne (cosa manca, promemoria).
  Immagini e video sono allegati Active Storage (`media`), nell'ordine in cui vanno caricati.
- **social_pages**: le pagine social gestite (nome, piattaforma, indirizzo, id sul social e token cifrato).
  Per un nuovo social si aggiunge la piattaforma in `SocialPage::PLATFORMS` e si crea la pagina.
- **publications**: su quali pagine esce ogni post, con l'id del post sul social, i file inviati e l'ultimo errore.

- **assistant_conversations** / **assistant_messages**: le chat con Claude, una per post (o per un post nuovo non ancora
  salvato). Ogni messaggio ha i suoi file (`has_many_attached :files`): gli allegati della persona, o le immagini create
  da Claude. Cancellando un post si cancellano anche la sua chat e i suoi file.

I file allegati ai post e quelli delle chat con Claude stanno in `storage/` (Active Storage), fuori da git:
**database e `storage/` vanno salvati insieme** per un backup completo.

### Backup e ripristino completi (dall'11/12/2026)

Primo meccanismo, volutamente semplice: i backup restano **su questa stessa macchina**, in `backup/` (fuori da git;
un'altra cartella con `BACKUP_PATH`). Se il disco si rompe si perdono anche loro: quando l'app avrà un hosting si
decide dove copiarli fuori. Il codice è in `AppBackup` e `AppRestore` (`app/services/`), sul modello del backup di
bat-gestionale.

Ogni backup è una cartella con **tutto quello che serve per rimettere in piedi l'app**:

```
backup/tinytales_development_2026-12-11_020000/
  database.dump    il database (pg_dump in formato «custom», compresso)
  storage/         i file di Active Storage: foto, video, musiche, immagini delle chat
  manifest.json    data, database, commit del codice, numero di record e di file, file mancanti
```

- **Automatico:** il server dell'app fa un backup al giorno. All'avvio controlla se l'ultimo ha più di 24 ore e solo
  allora ne fa uno; poi ricontrolla ogni ora. Riavviare spesso il server non moltiplica i backup. Si spegne con
  `BACKUP=0`. Il risultato finisce nel log (`[backup]`).
- **A mano:** `bin/rails backup:create` fa subito un backup; `bin/rails backup:list` elenca quelli presenti.
- **Spazio:** lo storage si copia con `rsync --link-dest`: i file già presenti nel backup precedente diventano
  collegamenti allo stesso file sul disco. Ogni backup è completo, ma occupa spazio solo per i file nuovi (Active
  Storage non modifica mai un file, ne crea uno nuovo). Si tengono gli ultimi 14 backup; i più vecchi si cancellano
  da soli.
- **Sicurezza:** prima il database, poi i file, così nessun record resta senza il suo file. Il backup si salva solo se
  `pg_dump` è riuscito, `pg_restore` sa rileggere il dump e i file sono stati copiati. Il manifest elenca i record il
  cui file mancava già nello storage.
- **Cosa non contiene:** `config/master.key`. I token dei social sono cifrati con le chiavi di `config/credentials`:
  dopo un ripristino servono le stesse. Va conservata a parte, per esempio in un gestore di password.

**Ripristino completo (database + file).** A server fermo:

```bash
bin/rails backup:list                                   # scegli il backup
bin/rails backup:restore                                # il più recente
bin/rails backup:restore BACKUP=tinytales_development_2026-12-11_020000
bin/rails db:migrate                                    # se il codice è più nuovo del backup
```

`backup:restore` mostra data e commit del backup e chiede di scrivere «ripristina» (oppure `CONFERMA=ripristina`).
Poi:

1. controlla il backup: manifest, dump leggibile e cartella dei file;
2. se il database c'è, **salva prima lo stato attuale** in un backup `…_prima-del-ripristino`, che la rotazione non
   cancella mai: se il ripristino era sbagliato, si torna indietro con `BACKUP=<quello>`;
3. se il database non c'è (disastro, macchina nuova) lo crea; poi lo riempie con `pg_restore --clean` in una sola
   transazione: o riesce tutto, o non cambia niente;
4. rende `storage/` identica a quella del backup (i file arrivati dopo si tolgono);
5. controlla che ogni record di Active Storage abbia il suo file.

Se il server è acceso si rifiuta di partire.

**Da zero, su una macchina vuota** (dopo un disastro): clonare il repository, `bundle install`, rimettere
`config/master.key`, copiare la cartella del backup in `backup/`, poi `bin/rails backup:restore` (crea da sé il
database) e `bin/rails db:migrate`.

## Pagine

- **Elenco** (`/posts`): tutti i post dal più recente, prima quelli senza data. Filtri Ransack per testo
  (titolo, testo, note), stato, pagina social, intervallo di date, solo post con note, ordine.
- **Dettaglio** (`/posts/:id`): testo con il pulsante «Copia testo», note, pagine social, immagini e video.
- **Nuovo post** (`/posts/new`, pulsante «Nuovo post» nell'elenco) e **Modifica** (`/posts/:id/edit`,
  pulsante «Modifica» nel dettaglio): stessa impaginazione del dettaglio, con tutti i campi modificabili.
  La pagina Facebook è già selezionata per i post nuovi.

Nel form i file già allegati si riordinano trascinandoli o con le frecce ← → (da tastiera e da telefono),
si tolgono con «Rimuovi» (si può annullare fino al salvataggio), e i nuovi si aggiungono in coda.
L'ordine è salvato nella colonna `posts.media_order` (id dei blob), perché Active Storage non ne tiene uno:
nelle viste si usa sempre `post.ordered_media`. Il form invia l'elenco completo dei file da tenere (id firmati) seguito dai nuovi:
quelli non più elencati vengono staccati. Se il salvataggio fallisce non cambia niente, e i nuovi file
vanno scelti di nuovo.

## Stati di un post

- Ogni post **nasce bozza**. Data e ora di pubblicazione si possono lasciare vuote finché è una bozza;
  programmati e pubblicati ce l'hanno sempre. Lo stato non si cambia dal form ma dai pulsanti della pagina del post:
  - una bozza ha sempre **Pubblica Ora** e **Programma**, qualunque data abbia;
  - **Pubblica Ora** → pubblicato subito; la data diventa quella vera di uscita;
  - **Programma** → la finestra di conferma propone la data del post se è futura (altrimenti va scelta),
    da 10 minuti a 30 giorni da adesso; programmato a quella data, che diventa la data del post
    (salvata solo se Facebook accetta);
  - il bottone blu è Programma se la bozza ha già una data futura, altrimenti Pubblica Ora;
  - post pubblicato → **Spubblica** → di nuovo bozza.
- Nella **vista a calendario** bozze e programmati si **trascinano** su un altro giorno, da oggi in poi: cambia la data,
  non l'ora; una bozza senza data prende le 18.30 (`Post::DEFAULT_TIME`, `Post#movable?`, `PostSync#reschedule!`, controller `calendar-move`). Un programmato si sposta anche sui
  social, con il velo di attesa; se un social rifiuta, resta alla data di prima. I pubblicati non si spostano.
- Il server ricontrolla l'ora al momento del clic (`Post#publish!`, `#schedule!`, `#unpublish!`).
- Un post si può sempre **modificare** ed **eliminare** (con conferma), in qualunque stato.

## Collegamento con i social

Ogni azione sul post vale anche sulle sue pagine social (oggi solo Facebook, con le Graph API di Meta):

| Nell'app | Su Facebook |
|---|---|
| **Pubblica** | il post viene pubblicato subito |
| **Programma** | il post viene programmato (Facebook accetta da 10 minuti a 30 giorni da adesso) |
| **Modifica** di un post programmato | viene ricreato con testo, file e ora nuovi, poi il vecchio viene tolto |
| **Modifica** di un post pubblicato | viene aggiornato il testo; foto e video Facebook non li lascia cambiare (l'app avvisa) |
| **Spubblica** | il post viene cancellato da Facebook; nell'app resta come bozza |
| **Elimina** | il post viene cancellato da Facebook e dall'app |

- Prima si chiama Facebook, poi si cambia lo stato: se Facebook rifiuta, il post resta com'era e si vede il motivo.
- Su Facebook un post può avere più foto oppure un solo video, non entrambi.
- Le pagine social di un post già programmato o pubblicato non si cambiano dal form: va prima spubblicato.
- I post programmati diventano «pubblicati» nell'app quando passa la loro ora (Facebook li pubblica da sé).
- I post pubblicati a mano su Facebook, fuori dall'app, non sono collegati: l'app non li può modificare né togliere
  (Facebook permette di modificare solo i post creati dalla stessa app), e lo segnala.
- Il codice: `PostSync` (cosa fare sui social per ogni azione), `SocialPublishers::Facebook` (le chiamate),
  `FacebookGraph::Client` (HTTP). Per un nuovo social basta un altro publisher in `SocialPublishers.for`.

### Informativa sulla privacy dell'app Meta (dall'11/12/2026)

L'app Meta «TinyTales» chiede due indirizzi pubblici (developers.facebook.com → TinyTales → Impostazioni
dell'app → Di base): **Informativa sulla privacy** ed **Eliminazione dei dati dell'utente**. Puntano a
un'informativa dedicata all'app, valida per tutte le organizzazioni:

- informativa: <https://claude.ai/artifact/HueCjNc7yxmgyJj18v74w8>
- eliminazione dei dati: <https://claude.ai/artifact/HueCjNc7yxmgyJj18v74w8#eliminazione-dati>

Il sorgente è versionato qui, in `docs/informativa-privacy/index.html` (una pagina HTML autonoma). Quando
l'app comincia a salvare dati nuovi o a usare un servizio esterno nuovo, si aggiorna il file (con la data di
«Ultimo aggiornamento») e lo si ripubblica sullo stesso artifact: l'indirizzo non cambia e su Meta non c'è
niente da toccare. Il robot di Meta su claude.ai legge solo il titolo, non il testo: se un giorno Meta segnala
l'informativa negli Avvisi dell'app, la si pubblica su un hosting statico (Netlify, Cloudflare Pages) e si
cambiano i due indirizzi.

### Collegare la pagina Facebook (una volta sola)

Serve un'app Meta tua, **in modalità Live**: in modalità sviluppo i post pubblicati dall'app li vede solo chi ha
un ruolo sull'app. Basta l'accesso standard, senza revisione di Meta, perché sei tu a gestire la pagina.

1. Su [developers.facebook.com](https://developers.facebook.com/), con l'account Facebook che gestisce la pagina:
   **Le mie app → Crea app**. Caso d'uso: gestione di una Pagina (*Manage everything on your Page*).
   Per passare in Live servono l'URL dell'informativa sulla privacy, una categoria e un'icona.
2. In **Impostazioni app → Di base** copia l'**ID app** e la **chiave segreta**.
3. Apri il [Graph API Explorer](https://developers.facebook.com/tools/explorer/), scegli l'app, poi
   **Token d'accesso utente** con i permessi `pages_show_list`, `business_management`, `pages_read_engagement`,
   `pages_manage_posts`, `read_insights` e `pages_read_user_content` (gli ultimi due servono per le statistiche dei post:
   visualizzazioni e persone, reazioni). Se nel Graph API Explorer un permesso non compare, va prima aggiunto all'app:
   Casi d'uso → «Gestisci tutto sulla tua Pagina» → Personalizza.
   `public_profile` Facebook lo aggiunge da sé. Servono **tutti**: un token senza uno di questi lo perde.
   `publish_video` non è disponibile, ma non serve: i video si pubblicano lo stesso.
   Nella finestra di Facebook seleziona la pagina della scuola. Copia il token generato.
4. Nel terminale:
   ```bash
   cd ~/Progetti/tinytales
   env -u DATABASE bin/rails social:facebook:connect ORGANIZZAZIONE=1   # chiede ID app, chiave segreta e token (questi due non compaiono a schermo)
   env -u DATABASE bin/rails social:facebook:check ORGANIZZAZIONE=1     # verifica: deve stampare il nome della pagina
   ```
   `ORGANIZZAZIONE` è l'id o il nome dell'organizzazione di cui collegare la pagina; finché nell'app ce n'è una sola
   si può omettere. Ogni organizzazione ha la sua pagina Facebook, con il suo token. Il comando collega una pagina
   già registrata: prima, in **Organizzazioni → Modifica**, compila nome e indirizzo della pagina e salva (anche senza
   abilitarla). Dallo stesso form una pagina si abilita o disabilita: disabilitandola se ne cancella il token.

L'app salva solo il token della pagina, **cifrato** nel database (le chiavi sono nelle credenziali di Rails,
protette da `config/master.key`, che non va mai condiviso né messo in git). ID app e chiave segreta non vengono salvati.
Il token della pagina non scade da solo, ma smette di funzionare se cambi la password di Facebook, perdi l'accesso
alla pagina o rimuovi l'app: in quel caso basta rifare `social:facebook:connect`.

La versione delle Graph API è `v26.0`; si cambia con la variabile `FACEBOOK_GRAPH_VERSION`.

### Collegare Instagram (dal 10/12/2026)

Instagram si pubblica attraverso la pagina Facebook, con lo stesso token: non c'è un collegamento a parte.

1. L'account Instagram deve essere **professionale** e **collegato alla pagina Facebook** (Meta Business Suite →
   Impostazioni → Account Instagram → Collega account: se serve, lo fa diventare professionale da sé).
2. Nell'app Meta, in **Casi d'uso**, aggiungi quello per gestire contenuti e messaggi su Instagram con i permessi
   `instagram_basic`, `instagram_content_publish`, `instagram_manage_insights` e `instagram_manage_contents`
   (quest'ultimo serve per togliere i post: Spubblica ed Elimina).
3. Genera il token utente con i permessi di Facebook più questi quattro, spuntando nella finestra di Facebook anche
   l'account Instagram, e rilancia `social:facebook:connect`: collega la pagina Facebook e crea (o aggiorna) la pagina
   Instagram dell'organizzazione. `social:facebook:check` controlla anche Instagram.

Cosa cambia rispetto a Facebook (vincoli di Instagram, non dell'app):
- **Serve almeno un'immagine.** Più immagini fanno un carosello (fino a 20).
- **I video solo con il token dell'utente di sistema** (vedi sotto): con il token della pagina Meta rifiuta il
  caricamento diretto (errore 500) e non scarica i video dai server di Facebook. Senza quel token un post con un video
  su Instagram si ferma subito con un messaggio.
- **Statistiche sotto le 5 persone:** Instagram non le dà («Not enough viewers»), soprattutto per le storie: si vedono quando ci sono.
- **Le immagini vanno in JPEG, con proporzioni fra 4:5 e 1,91:1** (le storie 9:16): l'app le converte e, se serve,
  aggiunge ai lati fasce con l'immagine stessa sfocata, senza tagliare niente. Il file nell'app non cambia.
  Instagram le vuole da un indirizzo pubblico: l'app le carica per qualche secondo come foto non pubblicate della pagina
  Facebook (invisibili) e poi le cancella.
- **Niente modifiche dopo la pubblicazione:** le API non lasciano cambiare né il testo né i file. Le modifiche restano
  nell'app, con un avviso; per portarle su Instagram si spubblica e si ripubblica (perdendo mi piace e commenti).
- **Niente programmazione da parte di Instagram:** all'ora stabilita pubblica l'app (`SocialScheduler`, un thread del
  server che gira ogni minuto). Vale anche per le storie, su Facebook e su Instagram. **L'app deve essere accesa** a
  quell'ora: se era spenta il post non esce in ritardo, resta segnato «Non uscito» e si decide dalla sua pagina
  (Pubblica Ora, Programma, o «Pubblica ora su Instagram» se sugli altri social è già uscito). Margine: 5 minuti.
  Per un secondo server di prova sullo stesso database: `SOCIAL_SCHEDULER=0`.
- **Statistiche:** dei post visualizzazioni, persone raggiunte, mi piace (fra le reazioni) e condivisioni; delle storie
  solo nelle 24 ore in cui sono visibili (l'app le rilegge ogni mezz'ora); dell'account visualizzazioni, persone
  raggiunte, interazioni e follower (solo il numero di adesso: lo storico si forma giorno per giorno). Le visite al
  profilo Meta non le dà più.
- **Importazione:** i post pubblicati direttamente su Instagram arrivano nell'app in sola lettura, come quelli di
  Facebook (le storie no). Se un giorno si attiva la condivisione automatica da Instagram a Facebook, un post fatto a
  mano su Instagram arriverebbe due volte (una per social).

#### Video su Instagram: il token dell'utente di sistema (dal 10/12/2026)

Meta lascia caricare i video su Instagram solo con il token di un **utente di sistema** del portfolio business che
**possiede** la pagina (provato il 10/12/2026 sulla Schola). Una volta per organizzazione:

1. In Meta Business Suite → **Impostazioni**, scegli il portfolio che possiede la pagina (in Account → Pagine non deve
   esserci «Richiesta inviata»: se c'è, la pagina è di un altro portfolio, e serve farsi aggiungere lì come amministratore).
2. **Account → App → Aggiungi → Connetti un ID app**: l'app TinyTales (un'app sta in un solo portfolio).
3. **Utenti → Utenti di sistema → Aggiungi**: nome `TinyTales`, ruolo Amministratore. Poi **Assegna risorse**: la pagina,
   l'account Instagram e l'app, con controllo completo.
4. **Genera token**: app TinyTales, scadenza **Mai**, permessi `business_management`, `pages_show_list`,
   `pages_read_engagement`, `pages_read_user_content`, `pages_manage_posts`, `read_insights`, `instagram_basic`,
   `instagram_content_publish`, `instagram_manage_insights`, `instagram_manage_contents`.
5. `bin/rails social:instagram:token ORGANIZZAZIONE=<id o nome>` e incolla il token (non si vede mentre lo scrivi):
   controlla tipo, permessi e accesso all'account, e lo salva per Instagram. Da lì i video passano.

Le foto da ospitare per Instagram restano sulla pagina Facebook, con il token della pagina. Rilanciare
`social:facebook:connect` non sostituisce il token dell'utente di sistema.

### Statistiche dei post (visualizzazioni, persone raggiunte, reazioni e condivisioni)

**Reazioni** (dal 26/11/2026): nella stessa richiesta, per ogni post, l'app legge anche il campo `reactions` del post,
con il totale e un conteggio per tipo (LIKE, LOVE, CARE, HAHA, WOW, SAD, ANGRY). Sono gli stessi numeri che si vedono
sotto il post; serve il permesso `pages_read_user_content`. La metrica degli insights `post_reactions_by_type_total`
non va usata, perché conta le azioni di reazione, comprese quelle sulle condivisioni e quelle tolte: per «Benvenuti»
dava 21 contro i 14 visibili. Si salvano il totale in `total_reactions` e il dettaglio in `reactions_by_type`
(`{"like" => 12, "love" => 2}`). Le reazioni compaiono come terza misura «Reazioni» in tutte le pagine e nel report:
nella pagina del post, nel popup e nel PDF anche con il dettaglio per tipo (👍 12 · ❤️ 2), con un terzo grafico
dell'andamento e con l'ordinamento «Più/Meno reazioni». Le letture salvate prima non hanno reazioni (nil): quei giorni
restano fuori dal grafico e dall'aumento giornaliero. Con due letture per post, una batch contiene 25 post.

**Condivisioni** (dal 26/11/2026): vengono dalle statistiche, cioè dalla voce `share` della metrica
`post_activity_by_action_type`, letta insieme a visualizzazioni e persone. Contano **tutte** le condivisioni fatte, anche
quelle private (profili con visibilità «Amici», gruppi chiusi) o poi cancellate. Per questo possono essere più di quelle
che si vedono sotto il post, ma sono stabili e non dipendono da chi guarda. Il campo `shares` del post **non va usato**:
conta solo le condivisioni che il token può vedere (le pubbliche), cambia da un'ora all'altra e non coincide con quello che
vede ciascuno (Open Day il 26/11: campo 6, Michele 7, statistiche 8). Si salvano in `total_shares` e compaiono come quarta
misura «Condivisioni» (icona a freccia) ovunque. Sotto il numero, nella pagina del post, nel popup e nel PDF, c'è la
didascalia sempre visibile «anche private o poi cancellate» (`STATS_CAPTIONS`); la spiegazione completa sta nel suggerimento
al passaggio del mouse e nella nota dei grafici. Ci sono anche il quarto grafico e l'ordinamento
«Più/Meno condivisioni». Con quattro misure i grafici sono disposti 2 × 2 nella pagina del post e nel PDF, uno sotto
l'altro nel popup.


Per ogni post pubblicato l'app salva le **visualizzazioni** (`post_media_view`) e le **persone raggiunte**
(`post_total_media_view_unique`) nella tabella `publication_metrics`. C'è una riga per pubblicazione e per giorno
(`measured_on`, in ora italiana), aggiornata a ogni lettura del giorno con l'ora esatta (`measured_at`). I numeri sono totali
dalla pubblicazione, perché Facebook non dà il dettaglio giorno per giorno. Quelli di un giorno li calcolano
`PublicationMetric#daily_views` e `#daily_reach` come differenza con il giorno letto prima, ma non se il post nel frattempo
è stato ripubblicato (`remote_id` diverso). Le righe sono legate alla pubblicazione, quindi a una pagina social precisa:
quando un post uscirà anche su altri social, ognuno avrà le sue.

- **Dove si vedono** (solo per i post pubblicati):
  - elenco a **lista**: colonna «Statistiche», con un'icona a occhio per le visualizzazioni e una a persone per quelle raggiunte;
  - elenco a **griglia**: le stesse icone e gli stessi numeri in un'etichetta chiara e discreta sopra la copertina;
  - **pagina del post** e **popup del calendario**: due riquadri «VISUALIZZAZIONI» e «PERSONE RAGGIUNTE» sotto lo stato,
    con il totale e l'aumento dall'ultimo giorno letto prima («+69 dal 26 nov», `PostStats.change`); in fondo due grafici
    dell'andamento nei giorni di lettura, ognuno nel suo riquadro (`TrendChart`, SVG disegnato sul server);
  - **report PDF**: gli stessi riquadri e grafici nella pagina di ogni post pubblicato.
- **Ordinamento:** nel filtro «Ordine» dell'elenco ci sono anche «Più/Meno visualizzazioni» e «Più/Meno persone raggiunte»
  (`s=views desc`, `s=reach asc`…: scope `Post.sort_by_views_desc` e simili, che Ransack usa da solo). Conta il totale
  salvato all'ultima lettura; i post senza numeri, come le bozze, vanno in fondo in entrambi i versi.
- **Quando si leggono:** le pagine si aprono subito con i numeri salvati; poi il browser chiede quelli aggiornati
  (controller Stimulus `stats-refresh` → `GET /posts/statistiche?ids=…&contesto=elenco|pagina|popup`, `PostsController#stats`).
  L'app li legge dai social e risponde con un Turbo Stream che sostituisce sul posto numeri e grafici.
  Il report PDF invece li aggiorna prima di generarsi, aspettando le risposte.
- **Grafici:** l'asse del tempo è proporzionale (i giorni senza lettura restano spazi) e le date si diradano da sole
  (ogni giorno, ogni 2/3/7/14 giorni, poi ogni 1/2/3/6/12 mesi) per non sovrapporsi. L'asse dei valori parte da zero
  con tacche tonde. I pallini su ogni lettura compaiono solo se sono pochi e ben distanziati; il valore finale è scritto
  in fondo alla linea. Al passaggio del mouse compaiono una linea guida e un suggerimento con data e valore.
- **Come:** tutte le letture partono in una sola richiesta (batch di Facebook, fino a 50 post; oltre, più richieste in parallelo).
  Per un video (reel) le statistiche stanno sul post che lo contiene: l'app chiede una volta il suo id e lo salva in
  `publications.remote_post_id`.
- **Limiti di Meta** (con il token della pagina: 4.800 chiamate ogni 24 ore × le persone che hanno interagito con la pagina;
  ogni post letto conta come una chiamata, anche dentro la batch):
  - un post letto da meno di un minuto non si rilegge (`PostMetrics::FRESH_FOR`);
  - se Facebook dice che l'uso ha raggiunto il 75% del limite, la pagina non viene interrogata per 15 minuti; se risponde
    «troppe chiamate» (errore 80001 o simili), per almeno 30, o di più se Meta stima un'attesa maggiore
    (`social_pages.metrics_paused_until`);
  - gli errori non bloccano mai le pagine né il report: restano i numeri salvati, e il problema finisce nel log
    (righe `[statistiche Facebook]`).
- **Codice:** `PostMetrics` (cosa leggere e quando frenare), `SocialMetrics::Facebook` (la lettura vera), `PostStats`
  (totali e andamento sommati sui social), `TrendChart` e `PostStatsHelper` (grafici, icone e numeri),
  `FacebookGraph::Client#batch` e `FacebookGraph::Usage` (l'uso dei limiti dalle intestazioni delle risposte).

## Assistente (Claude Code) nelle pagine di creazione e modifica

A destra del form c'è una chat con **Claude Code**, installato su questa macchina (`~/.local/bin/claude`).
Si apre e si chiude con «×» e «✦ Claude», e il browser ricorda la scelta. Il testo di Claude compare
lettera per lettera; i puntini animati compaiono solo nelle pause, cioè mentre Claude ragiona o usa
uno strumento e in chat non sta comparendo niente. La conversazione si salva
nel database, una per post, e si ritrova riaprendo il post. Quella di un post nuovo gli resta legata quando lo salvi.

- **Contesto:** Claude parte dalla cartella del sito, quindi carica memoria e convenzioni del progetto,
  e vede anche l'app. A ogni messaggio riceve lo stato attuale del form, anche se non è ancora salvato.
- **Proposte:** Claude non modifica mai il post. Risponde con blocchi ```` ```proposta:titolo ````, `testo`,
  `note`, `data` e `file`, che nella chat diventano riquadri con il pulsante **«Applica al form»**, o
  «Aggiungi al post» per i file. Poi si salva come sempre.
- **Permessi** (in `AssistantRunner#command`):
  - **Lettura:** solo file di sito, app e memoria del progetto. Sono vietati i segreti dell'app (`config/*.key`,
    `config/credentials*`, `.env*`) e tutto ciò che sta fuori da quelle tre cartelle (`AssistantRunner#outside_paths`),
    anche per Grep e Glob.
  - **Scrittura:** solo nella cartella di lavoro, `tmp/assistant/<token>/` (o `tmp/proposte/<token>/` per le proposte).
  - **Comandi:** da Bash solo ImageMagick (`convert`, `magick`, `montage`, `composite`, `identify`) e
    `bin/assistant posts` / `bin/assistant post ID`, che leggono il database senza modificarlo.
    ImageMagick gira con regole proprie (`tmp/imagemagick/<token>/policy.xml`, generate a ogni avvio): legge solo sito,
    risorse e file dei post, non trasforma file di testo in immagini e scrive solo nella cartella di lavoro.
  - **Isolamento:** Claude parte senza nessuna impostazione esterna (`--setting-sources ""`: né i permessi accumulati
    nelle impostazioni di Claude Code del sito o della home, né hook o plugin), senza i connettori MCP dell'account
    (`--strict-mcp-config`), con i soli strumenti Read, Glob, Grep, Edit, Write e Bash (`--tools`: niente web,
    sotto-agenti o skill) e con un ambiente ridotto alle variabili indispensabili (`AssistantRunner#claude_env`:
    nessuna chiave o password di altri progetti).
  - **Escluso:** niente git, niente modifiche a sito o app, niente pubblicazione sui social.
- **Allegati:** con «📎 Allega», o trascinandoli sulla chat, si mandano a Claude testi (`.txt`, `.md`, `.csv`), PDF,
  immagini e video, fino a 10 file per messaggio e 100 MB ciascuno. Si salvano sul messaggio e, durante la risposta, stanno nella cartella di lavoro;
  Claude legge testi, PDF e immagini e può proporre immagini e video per il post. Niente Word: va copiato il testo
  o salvato in PDF. Se un file non va bene, il messaggio non parte e non resta niente.
- **File della chat:** Claude lavora su file veri. Prima di ogni risposta la cartella di lavoro `tmp/assistant/<token>/`
  viene preparata con i file già salvati della chat (così Claude può riprendere e modificare un'immagine di prima);
  dopo la risposta le immagini nuove o modificate si salvano sul messaggio di Claude e la cartella si svuota.
  Script e file intermedi (con il prefisso `_`) non si conservano. Pulizia delle chat di post nuovi mai salvati:
  `bin/rails assistant:cleanup` (quelle ferme da più di 14 giorni; `GIORNI=30` per cambiare).
- **Cosa sa fare:** testi; grafiche composte con ImageMagick da foto, logo e locandine della scuola
  (17 font liberi di Google Fonts in `lib/assistant/risorse/font/`, logo in `lib/assistant/risorse/`).
  Unico vincolo di stile: un tono vivace e gioioso, adatto a una scuola dell'infanzia; per il resto le grafiche
  devono variare da un post all'altro. Non genera fotografie né video.
- **Istruzioni** che riceve Claude: `lib/assistant/istruzioni.md`.
- **Tecnica:** `POST /assistente/messaggi` risponde in streaming (`ActionController::Live`, una riga JSON
  per evento). `AssistantRunner` lancia `claude -p --output-format stream-json` e riprende la sessione
  con `--resume`. Il controller Stimulus `assistant` mostra la risposta e applica le proposte.
- Ogni messaggio usa l'abbonamento Claude Code di chi è collegato su questa macchina.

## Test

```bash
env -u DATABASE bin/rails test
```
