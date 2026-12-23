# MailGeek per macOS

Client email nativo in italiano per macOS 13 o successivo. Il pacchetto mailgeek.app si trova accanto alla cartella Save. Puoi copiarlo in Applicazioni.

Il selettore **Dark / Geek** cambia l’aspetto della finestra e ricorda la scelta. Il geco nero indica Dark e il geco chiaro indica Geek.

## Collegare una casella IMAP

1. Apri **mailgeek.app** e scegli **Aggiungi profilo…** nella barra laterale.
2. Inserisci un nome e il tuo indirizzo. In **Ricezione** scegli **IMAP** e inserisci server, porta TLS (di solito 993), nome utente e password del provider. L’accesso supporta password e password specifiche per app. I provider che richiedono esclusivamente OAuth2 non sono compatibili con questa versione.
3. Per inviare, compila anche **Invio SMTP** con i parametri del provider. Sono disponibili TLS diretto e STARTTLS.
4. Scegli **Salva**. Un clic sul nome dell’account apre Posta in arrivo; la freccia accanto al nome apre o richiude le cartelle. All’avvio MailGeek mostra gli account attivi aperti e ripristina l’ultimo elenco di cartelle dello stesso server e utente. Per gli account senza elenco salvato carica le cartelle via IMAP, anche se stai consultando le bozze o l’archivio. Le cartelle personali compaiono direttamente sotto quelle principali; le frecce aprono le sottocartelle. **Aggiorna cartelle** rilegge l’elenco dal server; in caso di errore compare **Riprova cartelle**. **Aggiorna** nella lista ricarica anche i messaggi; **Carica altri 50** estende la lista.
5. Seleziona un messaggio per leggerlo in anteprima. Nel menu **Messaggio** puoi cambiare lo stato letto o non letto e spostarlo in un’altra cartella. L’anteprima mostra il contenuto prima della conferma dello stato letto; il pallino blu scompare dopo la conferma del server.

**Conversazioni IMAP.** Apri un messaggio, premi **Mostra conversazione** sotto il testo e scegli una voce in **Nella stessa conversazione**. **Torna al messaggio** riapre il messaggio di partenza. La ricerca parte su richiesta e i risultati già caricati vengono riutilizzati nella sessione. Si ferma a 200 messaggi o 50 interrogazioni, mostrando un avviso se la conversazione è parziale. Geek cerca i collegamenti nelle intestazioni nella cartella corrente, in Posta in arrivo e in Posta inviata, anche oltre i primi 50 messaggi. Se hai configurato una cartella per le copie inviate, cerca anche lì. **Rispondi** nella barra risponde al messaggio selezionato. **Rispondi a questo messaggio** risponde alla voce aperta nella conversazione. La bozza conserva il collegamento al messaggio originale. Dopo la riapertura dell’app, Geek ricostruisce la conversazione dal server. I messaggi privi di riferimenti reciproci restano separati anche se hanno lo stesso oggetto.

**Cestino e Archivio IMAP.** L’icona del cestino sposta il messaggio nel Cestino del provider. Quando il server indica l’identificativo della copia spostata, **Annulla spostamento** nella barra in basso ripristina l’ultimo messaggio nella cartella di provenienza. Puoi anche aprire il Cestino e scegliere **Messaggio → Sposta in**. Nel Cestino il comando di eliminazione definitiva richiede conferma. Se il Cestino non viene riconosciuto, scegli la cartella in **Modifica profilo → Verifica e inviati → Cestino**. Nello stesso pannello puoi scegliere Spam e Archivio. Il pulsante **Archivia** compare quando il provider espone una cartella Archivio riconosciuta. Per gli account POP3, l’eliminazione dal server richiede conferma.

**Selezione multipla.** Nella lista centrale usa **⇧** per selezionare un intervallo o **⌘** per scegliere singole righe. Nel pannello a destra compaiono le azioni disponibili per l’intero gruppo. **Sposta in** richiede un account IMAP in comune. Dall’arrivo unificato puoi archiviare o spostare nel Cestino usando la cartella di ciascun account, quando è disponibile. L’eliminazione definitiva richiede una conferma che indica quanti messaggi saranno eliminati. Se un’operazione riesce solo in parte, MailGeek mostra il risultato e conserva in lista i messaggi rifiutati.

Lo spostamento usa IMAP MOVE oppure una copia confermata con COPYUID e un’eliminazione mirata tramite UIDPLUS. Se il server non fornisce la ricevuta, l’originale resta conservato e occorre controllare la destinazione prima di riprovare. L’eliminazione mirata richiede UIDPLUS o IMAP4rev2. L’app carica i messaggi remoti su richiesta, fino a 32 MiB per risposta. In **Verifica e inviati → Verifica account** vedi due esiti distinti per ricezione e SMTP. Il controllo SMTP usa NOOP dopo la connessione TLS e l’eventuale autenticazione. Con la scelta **Automatica**, MailGeek copia ogni messaggio spedito nella cartella degli inviati rilevata sul server; per Gmail e Outlook, che conservano da soli la posta spedita, non crea doppioni. Puoi anche indicare una cartella IMAP precisa oppure scegliere **Nessuna copia: la conserva il provider**. Se la copia fallisce dopo la consegna SMTP, apri il messaggio da **Bozze locali** e scegli **Completa copia**. La copia resta legata al server, alla porta e all’utente originali: se cambi questi dati, MailGeek interrompe il recupero finché non ripristini il profilo. **Salva messaggio inviato…** esporta il messaggio già trasmesso in formato EML, anche se il profilo è stato eliminato. Per le vecchie copie pendenti prive di questi riferimenti, usa l’esportazione EML: l’app conserva i file e non tenta una destinazione non verificabile.

## Ricerca, lettura HTML e arrivo unificato

- **Cerca in tutta la posta** nella barra laterale (⇧⌘F) cerca testo, oggetto e indirizzi. Scrivi una frase e premi **Invio**. In **Filtri…** puoi scegliere account, mittente, date iniziale e finale e **Con allegati**. Puoi usare anche un filtro da solo. La ricerca interroga le cartelle IMAP, legge i messaggi disponibili via POP3 e include i file dell’archivio locale e le bozze. Una ricerca POP3 può richiedere più tempo perché deve leggere i corpi dal server. L’elenco POP3 usa TOP per leggere le sole intestazioni; scarica il messaggio completo soltanto quando il server non supporta TOP. L’indicatore **…** segnala allegati ancora da verificare all’apertura. La ricerca locale e quella remota avanzano in parallelo; **Carica altri risultati** continua dalle pagine già esaminate. Ogni risultato indica la provenienza. Un messaggio presente in più cartelle può avere una riga per cartella. **Risultati parziali · Dettagli** indica quali origini hanno restituito un errore.
- **Arrivo unificato** raccoglie la posta in arrivo dei profili attivi con ricezione configurata, ordinata per data. La prima pagina carica fino a 50 messaggi per casella. Con **Rispondi** Geek prepara il profilo e la firma dell’account che ha ricevuto il messaggio. Il campo **Da** permette di cambiarli. **Aggiorna** rilegge le caselle. Fino a tre account procedono in parallelo; i messaggi già disponibili possono essere letti e gestiti senza aspettare gli account lenti. **Carica altri 50 per account** aggiunge le intestazioni mancanti.
- Aprendo una **mail HTML** puoi leggere titoli, tabelle, elenchi e collegamenti. **Mostra immagini** abilita le immagini esterne per il messaggio aperto. Le immagini MIME incorporate nei formati PNG, JPEG, GIF e WebP possono comparire subito. Il comando **Sorgente** mostra il messaggio originale.

## Riprendere un profilo

Se il Portachiavi rifiuta il salvataggio, nella scheda del profilo puoi scegliere **Usa le password solo per questa sessione** e premere **Salva** (o **Attiva profilo**). MailGeek conserva le impostazioni del profilo sul Mac e usa le password inserite fino alla chiusura dell’app. Alla riapertura, usa la matita per reinserirle. Per tornare al Portachiavi, togli la spunta e salva.

Se l’elenco degli account è vuoto, Geek cerca **mailgeek.INI** accanto all’app. Riconosce anche il nome INI storico, con qualsiasi combinazione di maiuscole e minuscole. Se manca un INI accanto all’app, cerca gli stessi nomi accanto alla cartella **Save** selezionata. Recupera i profili come bozze. Agli avvii successivi ritrovi i profili salvati con le tue modifiche. In **Account di posta** usa la matita accanto al nome, oppure **Gestisci account…**. La matita sui gruppi dell’archivio apre il profilo corrispondente; quando più profili condividono un gruppo puoi scegliere il nome.

**Salva bozza** conserva i dati già inseriti. Un clic sul profilo con la dicitura **Bozza** riapre il configuratore. Per preparare la casella, compila **Ricezione** e **Invio SMTP** con i parametri del provider e controlla la firma in **Firma**. In **Verifica e inviati → Verifica account** controlla entrambi gli esiti e scegli **Attiva profilo**. Per un profilo già attivo il pulsante è **Salva**. In **… → Gestisci profili…** puoi riaprire anche i profili già attivi. **Invia** propone il configuratore quando manca un mittente per SMTP. Dopo aver salvato il profilo, ritorni allo stesso messaggio e puoi confermare l’invio.

Per rimuovere un account, apri la matita accanto al nome, scegli **Elimina profilo…** e conferma con **Elimina**. La riga scompare da **Account di posta**. I gruppi in **Archivio locale** conservano i messaggi e le firme restano disponibili. Dopo la rimozione dell’ultimo account, l’elenco resta vuoto anche al riavvio. **File → Importa profili da INI…** permette di recuperare di nuovo i profili storici.

## Bozze locali e allegati

Se l’oggetto o il testo che hai scritto cita un allegato senza includere file, **Invia** mostra un avviso. Puoi aggiungere un file, continuare a scrivere o scegliere **Invia senza allegato**. Il testo citato e la firma sono esclusi dal controllo.

**Scrivi**, **Rispondi** e **Inoltra** aprono l’editor anche senza un account. Geek salva le modifiche sul Mac in **Archivio locale → Bozze locali**, accorpandole dopo circa mezzo secondo di pausa nella digitazione. Chiusura, invio e uscita dall’app salvano subito lo stato più recente. Per continuare in seguito usa **Chiudi**, seleziona il messaggio e premi **Riprendi bozza**. **Scarta** rimuove la bozza e i suoi file dopo conferma.

**Inoltra** chiede **Con allegati** o **Senza allegati** quando il messaggio contiene file. La scelta vale per la nuova bozza e lascia intatto l’originale. Le immagini incorporate nel corpo HTML sono escluse dagli inoltri di testo; le immagini allegate esplicitamente come file rimangono selezionabili. Questa versione compone email di testo semplice e non incorpora immagini nel corpo degli invii.

Trascina i file nell’editor o scegli **Allega…**. La bozza ne conserva una copia anche se sposti gli originali. Nel lettore, la graffetta segnala gli allegati e **Salva allegato…** consente di sceglierne uno da esportare. Con POP3 e negli archivi locali la prima indicazione si basa sulle intestazioni; **…** significa che il controllo degli allegati verrà completato alla lettura del messaggio.

## Firme per profilo

In **… → Gestisci firme…** puoi creare, importare e modificare firme di testo. In **Modifica profilo → Firma** scegli la firma predefinita e la posizione rispetto al testo citato. Anche un profilo in bozza può avere una firma. Cambiando mittente, Geek sostituisce la firma del messaggio e conserva ciò che hai scritto. Il menu **Firma** nella finestra di scrittura permette di scegliere una firma diversa per quel messaggio.

**Importa profili da INI…** recupera i collegamenti ai file firma presenti in **Save/Sign** accanto all’INI. Puoi ripetere l’importazione anche per i vecchi profili già presenti.

## Aprire gli archivi locali di MailGeek

In assenza di una cartella scelta in precedenza, Geek cerca Save accanto all’app. Se hai spostato l’app, usa **File → Apri archivio…** e seleziona Save. I file locali .txt e .eml si possono leggere, cercare anche nel testo ed esportare. La cartella Sign è disponibile dal comando **Firma → Inserisci da file…** nella finestra di composizione. Nel lettore sono disponibili il testo semplice o la vista HTML, il sorgente originale e il salvataggio degli allegati.

Per rimuovere un messaggio archiviato, selezionalo, clicca sul cestino nella barra degli strumenti e conferma **Sposta nel Cestino**. Il file è recuperabile dal Cestino del Mac.

Un clic sul nome di un gruppo locale apre le cartelle. **Tutti i messaggi** comprende anche i file storici privi di classificazione. Le altre viste utilizzano le sottocartelle presenti sul disco e, per le bozze, i salvataggi automatici storici.

**File → Importa profili da INI…** importa nomi, indirizzi e impostazioni dei server da mailgeek.INI e dai file INI storici. I profili storici entrano come POP3. Per convertirne uno, usa **Modifica profilo…**, scegli **IMAP** e inserisci il relativo server del provider. Le vecchie porte POP3 110 e SMTP 25 vengono proposte come 995 TLS e 587 STARTTLS. Inserisci nuovamente le password, custodite nel Portachiavi. Per i successivi aggiornamenti usa il comando di importazione dal menu File.

## Prestazioni e connessioni

MailGeek riusa le connessioni IMAP valide e conserva temporaneamente in memoria i messaggi già aperti, senza creare nuove copie della posta su disco. Le sessioni inattive scadono dopo circa un minuto; i cambi di profilo o password invalidano le sessioni precedenti. La cache dei messaggi ha un budget stimato di 64 MiB e viene svuotata alla chiusura dell’app.

Le risposte tardive non ripristinano messaggi già eliminati o pallini blu già rimossi. Cambiare messaggio annulla un download obsoleto; il contenuto già pronto viene mostrato mentre la marcatura come letto procede in sottofondo. Gli errori del filtro antispam compaiono separatamente nella barra di stato, con **Dettagli…** e **Riprova filtro**.

La ricezione usa TLS diretto (normalmente IMAP 993 e POP3 995); STARTTLS è disponibile per SMTP. **OAuth2 non è supportato**. Per MXroute si usano indirizzo completo e password della casella, come riportato nel [README principale](../README.md#limiti-attuali).

## Ricompilare e verificare

Da questa cartella, con i Command Line Tools di Apple:

```sh
./build.sh
./check.sh ../mailgeek.ini ../Save
```

La build genera un pacchetto universale Apple Silicon e Intel con firma locale ad hoc. I controlli usano conversazioni IMAP e POP3 simulate, verificano composizione e decodifica MIME e, quando vengono indicati i due percorsi, leggono i dati storici e riportano solo i conteggi.

## Compatibilità dei dati esistenti

Dalla 1.1.4 l’app usa esclusivamente l’identità **local.gm.MailGeek**, anche per il Portachiavi, con etichetta visibile **MailGeek**. Per trasferire profili e password delle versioni precedenti usa prima lo [strumento esterno di migrazione](../Migration/README.md). Le versioni fino alla 1.1.3 conservavano l’identità storica: questa scelta è superata dalla richiesta di GM dell’8 dicembre 2026. Save, INI e bozze non vengono rinominati o riscritti.

Per il recupero automatico dei profili si preferisce mailgeek.ini; in sua assenza viene proposto l’unico file INI leggibile nella cartella. Con più file usa Importa profili da INI. I salvataggi automatici esistenti sono riconosciuti dal formato del nome, senza dipendere da un marchio precedente.

## Report delle correzioni — 8 dicembre 2026

Le prime dieci correzioni mantenevano l’archivio Save, l’INI originale, le preferenze e il servizio del Portachiavi. Dalla 1.1.4 preferenze e password passano alla nuova identità tramite lo strumento esterno, conservando gli originali. I nuovi metadati delle bozze non contengono password. Le vecchie bozze restano leggibili anche se non hanno i campi aggiunti in questa versione.

| Caso | Problema e correzione | Verifica automatica |
|---|---|---|
| 1 — Copia degli inviati | Dopo l’invio SMTP poteva restare una copia da completare. Se in seguito cambiava il server del profilo, il tentativo poteva copiare la mail in un’altra casella. Ora la bozza registra server, porta e utente originali prima dell’invio; il recupero controlla anche che il protocollo sia ancora IMAP. Un cambiamento blocca la sola copia, conserva il messaggio e permette l’esportazione EML. | Invio simulato, copia fallita, riavvio, server diverso bloccato, ripristino del profilo e recupero senza secondo invio SMTP. Vecchia copia senza destinazione verificabile conservata. |
| 2 — Portachiavi | Una password inaccessibile faceva fallire l’intero elenco dei mittenti. Ora l’errore riguarda solo il profilo interessato, con una spiegazione nell’editor; gli altri mittenti restano disponibili. | Un account con accesso alle credenziali fallito accanto a un mittente utilizzabile. |
| 3 — Importazione INI | Due sezioni con nome, server e utente uguali potevano essere associate alla stessa scheda. Ora una scheda può essere abbinata una sola volta durante la stessa importazione; la sezione del file rimane l’identità principale. | Due sezioni omonime, un vecchio profilo conservato e reimportazione con gli stessi identificativi senza duplicati. |
| 4 — Risposte | La risposta sceglieva l’ultimo indirizzo tra parentesi angolari. Ora conserva l’intera lista Reply-To, gestisce nomi con virgole, commenti e indirizzi ripetuti. Per una mail spedita dal proprio account usa i destinatari originali. Se un indirizzo è errato segnala il problema, senza eliminarlo silenziosamente dalla lista. | Reply-To multiplo, nomi quotati, risposta a propria email e indirizzo errato. |
| 5 — Inoltri | Gli allegati non erano ripresi. Ora l’app chiede se includerli; solo i file scelti vengono copiati nella bozza locale e restano disponibili al riavvio. La copia mantiene nome e byte originali. | Inoltro con e senza allegati, riapertura delle bozze e contenuto MIME prodotto. |
| 6 — Indirizzi | La validazione accettava punti consecutivi o ai bordi della parte prima di @, etichette del dominio con trattini ai bordi e indirizzi troppo lunghi. Ora li rifiuta prima dell’invio, mantenendo validi i normali indirizzi con punti, sottodomini e tag +. | Casi validi e non validi, limiti di lunghezza e tentativo di aggiungere intestazioni con un ritorno a capo. |
| 7 — Charset dei nomi | I nomi estesi degli allegati venivano decodificati come UTF-8 anche quando indicavano un altro charset. Ora l’app ricostruisce i byte percentuali e usa il charset dichiarato. | Nomi accentati in UTF-8 e ISO-8859-1. |
| 8 — Nomi spezzati | Erano riconosciute soltanto le continuazioni codificate, non filename*0 / filename*1. Ora vengono ricomposte anche le continuazioni semplici e miste, prima di decodificare il nome completo. | Nome lungo diviso, continuazioni miste e carattere UTF-8 diviso tra due segmenti. |
| 9 — Graffetta | La lettura delle sole intestazioni o dei primi 128 KiB poteva nascondere allegati annidati. Ora l’archivio locale analizza la struttura completa; POP3 usa RETR per i multipart e quando TOP non è disponibile. IMAP legge la struttura BODYSTRUCTURE per parti, senza cercare semplici parole nel testo. | Allegato annidato dopo 128 KiB, elenco POP3 e strutture IMAP annidate o con nomi literal. |
| 10 — Immagini incorporate | I loghi del corpo HTML erano conteggiati e proposti come allegati. Ora le immagini con Content-ID o disposizione inline sono escluse da graffetta, filtro allegati e inoltri di testo, salvo disposizione esplicita attachment. Il lettore HTML può ancora mostrarle. Gli invii di questa versione sono di testo semplice e non generano immagini incorporate. | Logo HTML leggibile ma escluso dagli allegati; immagine esplicitamente allegata conservata; MIME dell’inoltro senza Content-ID. |

Il parser delle strutture IMAP segue i campi descritti nella [RFC 3501, sezione 7.4.2](https://www.rfc-editor.org/rfc/rfc3501.html#section-7.4.2). La nuova analisi completa degli allegati può rendere più lento il primo caricamento di archivi grandi e dei messaggi multipart POP3.

I controlli si eseguono con `./check.sh`, usando soltanto messaggi e server simulati. La verifica automatica copre la logica della scelta degli allegati e la persistenza delle bozze; il dialogo grafico e l’esportazione tramite pannello macOS richiedono anche una prova manuale. Non sono stati eseguiti invii reali o accessi alle caselle personali.

Verifica eseguita da Codex l’8 dicembre 2026 su macOS 27.2.1 / arm64: superati tutti i 18 gruppi di controlli, compilata la versione 1.1.1 (build 3), confermate le architetture arm64 e x86_64 e verificata la firma ad hoc con `codesign --verify --strict`. La build Intel è stata compilata ma non eseguita su un Mac Intel.

## Archivio non disponibile e Portachiavi — aggiornamento 1.1.2

Quando il percorso salvato dell’archivio non è leggibile, la lista mostra un avviso con il percorso e i pulsanti **Riprova** e **Apri archivio…**, al posto dell’errore generico di file non trovato. Ricollega il disco e usa Riprova oppure scegli un’altra cartella. Solo una scansione riuscita cambia l’archivio salvato. Una scelta fallita mantiene l’archivio precedente; l’app non crea, cancella o sposta archivi per risolvere l’errore.

La richiesta di macOS per leggere le password salvate è separata dall’accesso ai file dell’archivio. Nella 1.1.2 il nome storico del servizio era mantenuto per la compatibilità; dalla 1.1.4 questa scelta è sostituita dalla migrazione esterna. Per la copia di MailGeek compilata localmente, inserisci la password del Portachiavi login e scegli Sempre per autorizzare l’accesso; un aggiornamento dell’app può richiedere nuovamente il consenso. [Riferimento Apple](https://support.apple.com/guide/keychain-access/if-a-trusted-app-asks-for-keychain-access-kyca1331/mac).

## Identità dell’app e Portachiavi — aggiornamento 1.1.4

Su richiesta di GM, rimosso ogni riferimento al vecchio marchio dai sorgenti compilati dell’app. Bundle identifier, firma e servizio del Portachiavi sono local.gm.MailGeek; le voci create o aggiornate hanno etichetta MailGeek. Il riconoscimento degli archivi esistenti usa formati generici, conservando i file originali.

Il trasferimento delle preferenze e delle password delle versioni precedenti è affidato esclusivamente a Migration/, che non viene incluso nel pacchetto. Occorre chiudere l’app e avviare bash Migration/migrate.sh prima di usare la 1.1.4. Il consenso di macOS sul vecchio nome può comparire durante questa operazione separata; l’app nuova non consulta la vecchia voce. Il migratore non cancella originali, non sovrascrive le password della nuova destinazione e non salva segreti in file temporanei. Profili e firme vengono uniti per ID, dando precedenza ai record già presenti nella nuova destinazione.

La migrazione reale del Portachiavi richiede l’interazione dell’utente e non è stata eseguita da Codex. Il nuovo gruppo di controlli verifica con dati sintetici conservazione dei record, precedenza delle preferenze recenti, ripetibilità, errore di accesso e rifiuto di credenziali malformate.

Verifiche di Codex dell’8 dicembre 2026 su macOS 27.2.1 / arm64: tutti i 21 gruppi superati, migratore compilato senza eseguirlo, sintassi dello script verificata, app universale compilata e firma controllata. Versione 1.1.4, build 6; identificativo di firma e plist local.gm.MailGeek. Ricerca senza distinzione di maiuscole su nomi e contenuti di tutti i file del pacchetto: zero occorrenze del vecchio marchio, migratore assente dal pacchetto. Il linker Intel ripete l’avviso noto; runtime Intel e trasferimento dei dati personali non collaudati. Modifiche locali, non pubblicate su GitHub da questa sessione.

Aggiunto un gruppo di controlli sintetici per archivio assente, conservazione del percorso al riavvio, ricollegamento del disco, selezione fallita e cambio esplicito riuscito. I percorsi reali degli archivi dell’utente non sono inclusi nei test o nella documentazione pubblica.

Verifica della 1.1.2 (build 4), eseguita da Codex l’8 dicembre 2026 su macOS 27.2.1 / arm64: superati tutti i 19 gruppi di controlli, build arm64/x86_64 completata e firma ad hoc verificata. Il nuovo avviso grafico resta da provare interattivamente; la richiesta del Portachiavi resta gestita da macOS. Questa correzione è disponibile localmente e non è stata pubblicata da questa sessione su GitHub.

## Cartelle degli account — aggiornamento 1.1.3

Lo screenshot segnalato mostra account IMAP aperti con la sola Posta in arrivo. Nel codice il risultato di LIST dipendeva dal token della vista dei messaggi: passando alle bozze o a un’altra vista, l’elenco poteva essere scartato. All’avvio non esisteva un caricamento dedicato alla barra laterale e mancava un’indicazione dell’errore sotto l’account.

La 1.1.3 assegna al caricamento delle cartelle un token per account, indipendente dalla selezione. Il risultato rimane disponibile anche quando cambia la vista. L’avvio carica gli elenchi mancanti e ripristina quelli salvati localmente; nome del server, porta e utente devono corrispondere al profilo. La cache non contiene password o messaggi. Se cambi server, utente o protocollo, o rimuovi il profilo, la relativa cache viene invalidata e le risposte del vecchio account vengono scartate.

La barra laterale mostra caricamento, errore e riprova per ogni account. Un aggiornamento fallito conserva l’ultimo elenco riuscito; **Aggiorna cartelle** lo rilegge dal server. Le cartelle personali non sono più nascoste in un ulteriore gruppo Cartelle. Il nome dell’account apre Arrivo; la freccia controlla l’espansione. Gli account attivi sono aperti al riavvio.

Il test di regressione usa sessioni simulate: cambio vista durante LIST, riavvio con cache, errore e riprova, rinomina e cambio server, rimozione e risposta ritardata dopo il cambio utente. Il controllo non accede alle caselle personali. La visualizzazione e il collegamento ai provider dell’utente richiedono ancora una prova manuale con il nuovo pacchetto.

Verificato da Codex l’8 dicembre 2026 su macOS 27.2.1 / arm64: tutti i 20 gruppi superati, build universale completata, firma verificata e versione 1.1.3 (build 5) confermata nel pacchetto. Il linker Intel ripete l’avviso sull’archivio di compatibilità dei Command Line Tools; la compilazione termina con successo, ma il runtime Intel non è collaudato. Modifiche locali, non pubblicate su GitHub da questa sessione.

## Verifica delle ottimizzazioni — 11 dicembre 2026

Verifiche locali di Codex con dati sintetici e server simulati: 37 gruppi superati, comprese le prove su riuso e scadenza delle sessioni, cache limitata, pagine senza duplicati, risultati progressivi, account lenti, bozze accorpate, protezione delle ricevute SMTP e spostamento tramite COPY con UIDPLUS. Le verifiche datate nelle sezioni precedenti descrivono le versioni e i comportamenti di quel momento. Resta il collaudo grafico e con il provider reale.

## Correzioni del 14 dicembre 2026

| Problema | Correzione | Verifica automatica |
|---|---|---|
| Posta spedita non conservata | Senza una scelta esplicita, il messaggio non restava né sul server né sul Mac. Ora la copia va nella cartella degli inviati rilevata; la scelta resta modificabile in **Verifica e inviati**. | Cartella rilevata, scelta esplicita, copia disattivata, Gmail, POP3 e invio simulato. |
| Rispondi bloccato | Un nome del mittente con virgola o punto e virgola codificati impediva di aprire la risposta. Ora gli indirizzi si leggono dalle intestazioni originali; un mittente illeggibile non blocca un Reply-To valido. | Nomi codificati Q e B, Reply-To, risposta a propria mail, regole antispam. |
| Foto da iPhone e Apple Mail | Le immagini «inline» con nome file non comparivano e non si potevano salvare. Ora restano escluse solo le immagini richiamate dal corpo HTML. | Foto inline, logo richiamato dall’HTML, struttura IMAP. |
| Ricerca globale | Posta in arrivo e Inviati vengono interrogate per prime; Spam e Cestino per ultime. | Ordine delle cartelle e ricerca simulata. |
| Date storiche | Anni a due cifre e fusi orari con nome (GMT, EST, CET) vengono letti correttamente. | Formati obsoleti a confronto con la forma completa. |
| Allegati grandi su linee lente | Il tempo concesso all’invio SMTP e alla copia negli inviati cresce con la dimensione. Un invio interrotto a metà caricamento è un errore certo, non una consegna incerta. | Non coperto da prove automatiche: richiede un server reale. |
| Messaggi spediti classificati come spam | Testo e oggetto erano sempre codificati in base64, anche quando erano semplice ASCII: un segnale che i filtri antispam penalizzano. Ora il testo parte in chiaro (7bit) o in quoted-printable e l’oggetto viene codificato solo se contiene caratteri non ASCII. | Testo ASCII e accentato, righe lunghe, spazi finali, riga «From», oggetto lungo ripiegato, andata e ritorno. |
| Nomi codificati spezzati, INI senza porta SMTP | Le parole codificate adiacenti si uniscono prima della decodifica; un INI senza porta SMTP propone 587 STARTTLS. | Casi sintetici. |

Verifica locale: 45 gruppi di controlli superati con server simulati, build universale compilata e firma verificata. La nuova scelta nel pannello del profilo e l’invio reale richiedono una prova manuale.

### Nome del mittente, Cc, Ccn e Rispondi a tutti

- **Nome del mittente.** Nel profilo, sotto l’indirizzo, il campo **Nome del mittente** stabilisce come appari ai destinatari, per esempio «Mario Rossi <mario@example.com>». Se resta vuoto parte il solo indirizzo, come prima. L’importazione da INI legge `FullName`.
- **Cc e Ccn.** Nell’editor il pulsante **Cc, Ccn** accanto al campo **A** mostra i due campi. Il campo **A** resta obbligatorio. Un indirizzo ripetuto in più campi viene usato una sola volta. I destinatari in Ccn ricevono il messaggio ma non compaiono nel testo trasmesso: restano visibili solo nella copia salvata negli inviati, alla voce **Ccn**.
- **Rispondi a tutti.** Il nuovo pulsante nella barra mette il mittente (o il Reply-To) in **A** e gli altri destinatari originali in **Cc**, escludendo il tuo indirizzo. Se un’intestazione originale non è interpretabile, quei destinatari vengono omessi: controlla i campi prima di inviare.

Verifica locale dopo queste aggiunte: 46 gruppi di controlli superati. I nuovi campi dell’editor e del profilo e il pulsante nella barra sono compilati ma non provati a mano.

### Richiesta di file con [allegato]

Per chiedere un documento senza riceverlo come allegato, scrivi `[allegato]` nel testo del messaggio. All’invio il codice diventa il link a una pagina esterna: il destinatario carica lì il file, ottiene un indirizzo e lo incolla nella risposta. Il file non passa dalla posta.

Nel messaggio ricevuto il link compare come scritta **carica il file**, in blu, che si apre in una nuova scheda: l’indirizzo, lungo, resta nascosto. Per questo i messaggi con `[allegato]` partono con due versioni, HTML e testo semplice; chi legge solo il testo semplice vede l’indirizzo per esteso. La scritta prende la maiuscola a inizio riga o dopo un punto.

- **Impostazione.** **Archivio e profili → Richiesta di file…**: indica l’indirizzo della pagina di caricamento (deve iniziare con `https://`). **Apri la pagina** mostra nel browser il link che riceverebbe il destinatario. Con l’indirizzo vuoto la funzione è spenta e `[allegato]` resta scritto com’è.
- **Segreto dei link, facoltativo.** Serve solo se la pagina accetta esclusivamente link firmati (stesso formato di `UploadToken` in Pico: dati in base64url, punto, firma HMAC-SHA256). In quel caso ogni link vale 30 giorni. Il segreto è custodito nel Portachiavi; se non è più leggibile l’invio viene bloccato, per non spedire un link che la pagina rifiuterebbe.
- **Copia link.** Per chiedere un file da un altro programma (altra posta, messaggistica): **Archivio e profili → Copia link per richiesta di file** mette negli appunti lo stesso link, firmato se la pagina lo richiede. Lo stesso pulsante è nella finestra **Richiesta di file…**.
- **Dove agisce.** Solo nel testo che scrivi tu: il testo citato e la firma non vengono toccati. Sotto l’editor una riga avvisa quando il codice è presente.
- **Pagina pronta.** La cartella `Carica/` del progetto contiene una pagina PHP da pubblicare sul proprio spazio web: istruzioni in `Carica/README.md`.
- **Limiti.** MailGeek non controlla la pagina: tipi di file ammessi, dimensione massima e durata dei file dipendono dal servizio indicato. Provata con invii reali il 16/12/2026.

Verifica locale: 47 gruppi di controlli superati.
