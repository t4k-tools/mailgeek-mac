# MailGeek per macOS

Client email nativo in italiano per macOS 13 o successivo. Il pacchetto mailgeek.app si trova accanto alla cartella Save. Puoi copiarlo in Applicazioni.

Il selettore **Dark / Geek** cambia l’aspetto della finestra e ricorda la scelta. Il geco nero indica Dark e il geco chiaro indica Geek.

## Collegare una casella IMAP

1. Apri **mailgeek.app** e scegli **Aggiungi profilo…** nella barra laterale.
2. Inserisci un nome e il tuo indirizzo. In **Ricezione** scegli **IMAP** e inserisci server, porta TLS (di solito 993), nome utente e password del provider. L’accesso supporta password e password specifiche per app. I provider che richiedono esclusivamente OAuth2 non sono compatibili con questa versione.
3. Per inviare, compila anche **Invio SMTP** con i parametri del provider. Sono disponibili TLS diretto e STARTTLS.
4. Scegli **Salva**. Un clic sul nome dell’account apre o richiude le cartelle. All’apertura Geek carica la posta in arrivo e le cartelle disponibili via IMAP, comprese le etichette esposte dal provider. Le cartelle principali disponibili compaiono subito sotto il nome dell’account. Apri **Cartelle** per vedere le altre cartelle e le loro sottocartelle. **Aggiorna** rilegge l’elenco dal server. **Carica altri 50** estende la lista.
5. Seleziona un messaggio per leggerlo in anteprima. Nel menu **Messaggio** puoi cambiare lo stato letto o non letto e spostarlo in un’altra cartella. L’anteprima conserva lo stato di lettura.

**Conversazioni IMAP.** Apri un messaggio e, sotto il testo, espandi una voce in **Nella stessa conversazione**. Geek cerca i collegamenti nelle intestazioni nella cartella corrente, in Posta in arrivo e in Posta inviata, anche oltre i primi 50 messaggi. Se hai configurato una cartella per le copie inviate, cerca anche lì. **Rispondi** nella barra risponde al messaggio selezionato. **Rispondi a questo messaggio** risponde alla voce espansa. La bozza conserva il collegamento al messaggio originale. Dopo la riapertura dell’app, Geek ricostruisce la conversazione dal server. I messaggi privi di riferimenti reciproci restano separati anche se hanno lo stesso oggetto.

**Cestino e Archivio IMAP.** L’icona del cestino sposta il messaggio nel Cestino del provider. Quando il server indica l’identificativo della copia spostata, **Annulla spostamento** nella barra in basso ripristina l’ultimo messaggio nella cartella di provenienza. Puoi anche aprire il Cestino e scegliere **Messaggio → Sposta in**. Nel Cestino il comando di eliminazione definitiva richiede conferma. Se il Cestino non viene riconosciuto, scegli la destinazione da **Sposta in**. Il pulsante **Archivia** compare quando il provider espone una cartella Archivio riconosciuta. Per gli account POP3, l’eliminazione dal server richiede conferma.

Lo spostamento richiede il comando IMAP MOVE. L’eliminazione mirata richiede UIDPLUS o IMAP4rev2. L’app carica i messaggi remoti su richiesta, fino a 32 MiB per risposta. In **Verifica e inviati → Verifica account** vedi due esiti distinti per ricezione e SMTP. Il controllo SMTP usa NOOP dopo la connessione TLS e l’eventuale autenticazione. Per conservare gli inviati puoi lasciare **Gestita dal provider** oppure scegliere una cartella IMAP dopo la verifica. Se la copia fallisce dopo la consegna SMTP, apri il messaggio da **Bozze locali** e scegli **Completa copia**. La copia resta legata al server, alla porta e all’utente originali: se cambi questi dati, MailGeek interrompe il recupero finché non ripristini il profilo. **Salva messaggio inviato…** esporta il messaggio già trasmesso in formato EML, anche se il profilo è stato eliminato. Per le vecchie copie pendenti prive di questi riferimenti, usa l’esportazione EML: l’app conserva i file e non tenta una destinazione non verificabile.

## Ricerca, lettura HTML e arrivo unificato

- **Cerca in tutta la posta** nella barra laterale (⇧⌘F) cerca testo, oggetto e indirizzi. Scrivi una frase e premi **Invio**. In **Filtri…** puoi scegliere account, mittente, date iniziale e finale e **Con allegati**. Puoi usare anche un filtro da solo. La ricerca interroga le cartelle IMAP, legge i messaggi disponibili via POP3 e include i file dell’archivio locale e le bozze. Una ricerca POP3 può richiedere più tempo perché deve leggere i corpi dal server. Anche l’elenco POP3 legge il messaggio completo quando le intestazioni indicano un contenuto multipart, per distinguere gli allegati dalle immagini incorporate. Ogni risultato indica la provenienza. Un messaggio presente in più cartelle può avere una riga per cartella. **Risultati parziali · Dettagli** indica quali origini hanno restituito un errore.
- **Arrivo unificato** raccoglie la posta in arrivo dei profili attivi con ricezione configurata, ordinata per data. La prima pagina carica fino a 50 messaggi per casella. Con **Rispondi** Geek prepara il profilo e la firma dell’account che ha ricevuto il messaggio. Il campo **Da** permette di cambiarli. **Aggiorna** rilegge le caselle.
- Aprendo una **mail HTML** puoi leggere titoli, tabelle, elenchi e collegamenti. **Mostra immagini** abilita le immagini esterne per il messaggio aperto. Le immagini MIME incorporate nei formati PNG, JPEG, GIF e WebP possono comparire subito. Il comando **Sorgente** mostra il messaggio originale.

## Riprendere un profilo

Se il Portachiavi rifiuta il salvataggio, nella scheda del profilo puoi scegliere **Usa le password solo per questa sessione** e premere **Salva** (o **Attiva profilo**). MailGeek conserva le impostazioni del profilo sul Mac e usa le password inserite fino alla chiusura dell’app. Alla riapertura, usa la matita per reinserirle. Per tornare al Portachiavi, togli la spunta e salva.

Se l’elenco degli account è vuoto, Geek cerca **mailgeek.INI** accanto all’app. Riconosce anche il nome INI storico, con qualsiasi combinazione di maiuscole e minuscole. Se manca un INI accanto all’app, cerca gli stessi nomi accanto alla cartella **Save** selezionata. Recupera i profili come bozze. Agli avvii successivi ritrovi i profili salvati con le tue modifiche. In **Account di posta** usa la matita accanto al nome, oppure **Gestisci account…**. La matita sui gruppi dell’archivio apre il profilo corrispondente; quando più profili condividono un gruppo puoi scegliere il nome.

**Salva bozza** conserva i dati già inseriti. Un clic sul profilo con la dicitura **Bozza** riapre il configuratore. Per preparare la casella, compila **Ricezione** e **Invio SMTP** con i parametri del provider e controlla la firma in **Firma**. In **Verifica e inviati → Verifica account** controlla entrambi gli esiti e scegli **Attiva profilo**. Per un profilo già attivo il pulsante è **Salva**. In **… → Gestisci profili…** puoi riaprire anche i profili già attivi. **Invia** propone il configuratore quando manca un mittente per SMTP. Dopo aver salvato il profilo, ritorni allo stesso messaggio e puoi confermare l’invio.

Per rimuovere un account, apri la matita accanto al nome, scegli **Elimina profilo…** e conferma con **Elimina**. La riga scompare da **Account di posta**. I gruppi in **Archivio locale** conservano i messaggi e le firme restano disponibili. Dopo la rimozione dell’ultimo account, l’elenco resta vuoto anche al riavvio. **File → Importa profili da INI…** permette di recuperare di nuovo i profili storici.

## Bozze locali e allegati

**Scrivi**, **Rispondi** e **Inoltra** aprono l’editor anche senza un account. Geek salva le modifiche sul Mac in **Archivio locale → Bozze locali**. Per continuare in seguito usa **Chiudi**, seleziona il messaggio e premi **Riprendi bozza**. **Scarta** rimuove la bozza e i suoi file dopo conferma.

**Inoltra** chiede **Con allegati** o **Senza allegati** quando il messaggio contiene file. La scelta vale per la nuova bozza e lascia intatto l’originale. Le immagini incorporate nel corpo HTML sono escluse dagli inoltri di testo; le immagini allegate esplicitamente come file rimangono selezionabili. Questa versione compone email di testo semplice e non incorpora immagini nel corpo degli invii.

Trascina i file nell’editor o scegli **Allega…**. La bozza ne conserva una copia anche se sposti gli originali. Nel lettore, la graffetta segnala gli allegati e **Salva allegato…** consente di sceglierne uno da esportare. Con POP3 la prima indicazione si basa sulle intestazioni e viene aggiornata alla lettura del messaggio.

## Firme per profilo

In **… → Gestisci firme…** puoi creare, importare e modificare firme di testo. In **Modifica profilo → Firma** scegli la firma predefinita e la posizione rispetto al testo citato. Anche un profilo in bozza può avere una firma. Cambiando mittente, Geek sostituisce la firma del messaggio e conserva ciò che hai scritto. Il menu **Firma** nella finestra di scrittura permette di scegliere una firma diversa per quel messaggio.

**Importa profili da INI…** recupera i collegamenti ai file firma presenti in **Save/Sign** accanto all’INI. Puoi ripetere l’importazione anche per i vecchi profili già presenti.

## Aprire gli archivi locali di MailGeek

In assenza di una cartella scelta in precedenza, Geek cerca Save accanto all’app. Se hai spostato l’app, usa **File → Apri archivio…** e seleziona Save. I file locali .txt e .eml si possono leggere, cercare anche nel testo ed esportare. La cartella Sign è disponibile dal comando **Firma → Inserisci da file…** nella finestra di composizione. Nel lettore sono disponibili il testo semplice o la vista HTML, il sorgente originale e il salvataggio degli allegati.

Per rimuovere un messaggio archiviato, selezionalo, clicca sul cestino nella barra degli strumenti e conferma **Sposta nel Cestino**. Il file è recuperabile dal Cestino del Mac.

Un clic sul nome di un gruppo locale apre le cartelle. **Tutti i messaggi** comprende anche i file storici privi di classificazione. Le altre viste utilizzano le sottocartelle presenti sul disco e, per le bozze, i salvataggi automatici storici.

**File → Importa profili da INI…** importa nomi, indirizzi e impostazioni dei server da mailgeek.INI e dai file INI storici. I profili storici entrano come POP3. Per convertirne uno, usa **Modifica profilo…**, scegli **IMAP** e inserisci il relativo server del provider. Le vecchie porte POP3 110 e SMTP 25 vengono proposte come 995 TLS e 587 STARTTLS. Inserisci nuovamente le password, custodite nel Portachiavi. Per i successivi aggiornamenti usa il comando di importazione dal menu File.

## Ricompilare e verificare

Da questa cartella, con i Command Line Tools di Apple:

```sh
./build.sh
./check.sh ../mailgeek.ini ../Save
```

La build genera un pacchetto universale Apple Silicon e Intel con firma locale ad hoc. I controlli usano conversazioni IMAP e POP3 simulate, verificano composizione e decodifica MIME e, quando vengono indicati i due percorsi, leggono i dati storici e riportano solo i conteggi.

## Compatibilità dei dati esistenti

La rinomina in MailGeek mantiene gli identificativi tecnici delle preferenze e del Portachiavi, così i profili e le password già salvati restano accessibili. Restano supportati i nomi storici dei file INI e dei salvataggi automatici. L’archivio Save e il file INI originale non vengono rinominati o riscritti dalla rinomina dell’app.

## Report delle correzioni — 8 dicembre 2026

Le correzioni mantengono l’archivio Save, l’INI originale, le preferenze e il servizio del Portachiavi. I nuovi metadati delle bozze non contengono password. Le vecchie bozze restano leggibili anche se non hanno i campi aggiunti in questa versione.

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
