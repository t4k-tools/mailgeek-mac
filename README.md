<p align="center">
  <img src="Mac/Resources/MailGeek.png" alt="Icona MailGeek con geco verde" width="160" height="160">
</p>

# MailGeek per macOS

Un client email nativo per leggere, cercare e organizzare la posta sul Mac. Interfaccia in italiano, ricezione IMAP e POP3, invio SMTP e archivio locale.

**Versione 1.1.4** · **macOS 13+** · **Apple Silicon e Intel** · Swift / SwiftUI / AppKit

MailGeek appartiene alla famiglia **t4k — Tools for Knowledge**. L’integrazione nella futura suite t4k Office è in progettazione; questo repository contiene l’applicazione autonoma.

## Funzioni

| Area | Cosa puoi fare |
|---|---|
| Account | Configurare profili IMAP e POP3 e un server SMTP con TLS diretto o STARTTLS. |
| Lettura | Consultare cartelle, messaggi di testo e HTML, sorgente originale e allegati. L’apertura di un messaggio IMAP lo segna come letto e rimuove il pallino blu. Le immagini esterne richiedono il consenso per il messaggio. |
| Conversazioni | Usare **Mostra conversazione** per ritrovare messaggi collegati dalle intestazioni nelle cartelle IMAP, anche oltre la pagina visibile. |
| Ricerca | Cercare nella posta remota, nell’archivio locale e nelle bozze, con filtri e risultati progressivi a pagine. |
| Arrivo unificato | Consultare gli account attivi in un elenco comune e rispondere con il profilo e la firma corrispondenti. |
| Composizione | Scrivere, rispondere e inoltrare email di testo semplice; scegliere se includere gli allegati negli inoltri. |
| Bozze e firme | Riprendere bozze salvate sul Mac e conservare copie locali degli allegati e firme per profilo. |
| Inviati | Completare una copia IMAP fallita senza ripetere l’invio SMTP, verificando la destinazione originale; esportare il messaggio già inviato in EML. |
| Antispam | Spostare in Spam, bloccare il mittente o il dominio e recuperare i falsi positivi con «Non è spam». |
| Archivio | Leggere, cercare ed esportare file TXT ed EML e recuperare profili da un INI locale. |
| Aspetto | Scegliere fra Dark e Geek, con preferenza persistente. |

## Compilazione e avvio

Servono un Mac e i **Command Line Tools di Apple**, con Swift e Clang. Non sono richiesti pacchetti Swift esterni. Lo script usa librerie e framework forniti da macOS.

```sh
git clone https://github.com/t4k-tools/mailgeek-mac.git
cd mailgeek-mac
./Mac/build.sh
open mailgeek.app
```

La build genera `mailgeek.app` nella cartella principale, con entrambe le architetture arm64 e x86_64 e firma locale **ad hoc**. Puoi copiarla in Applicazioni. Non è una distribuzione notarizzata da Apple. Il pacchetto compilato non è incluso nel repository.

## Collegare un account

1. Apri **MailGeek** e scegli **Aggiungi profilo…**.
2. In **Ricezione**, scegli IMAP o POP3 e inserisci i parametri TLS del provider.
3. Compila **Invio SMTP** con server, porta e modalità di sicurezza.
4. In **Verifica e inviati**, usa **Verifica account** per controllare separatamente ricezione e invio e, con IMAP, scegliere l’eventuale cartella per la copia degli inviati.
5. Salva il profilo. Le password sono custodite nel Portachiavi; è disponibile anche l’uso delle password limitato alla sessione.

Per tutti i comandi e i casi di recupero consulta la [guida operativa](Mac/README.md).

Le cartelle IMAP vengono caricate anche quando stai consultando le bozze o l’archivio. L’ultimo elenco riuscito viene conservato per lo stesso account e ripristinato al riavvio. Sotto ogni account trovi lo stato di caricamento e **Aggiorna cartelle**, oppure l’errore con **Riprova cartelle**. Le cartelle personali sono visibili direttamente sotto quelle principali; la freccia accanto al nome apre o chiude l’account.

Dopo lo spostamento nel Cestino o l’eliminazione, la lista seleziona il messaggio successivo fra quelli visibili. Se era l’ultima riga, seleziona la precedente; se la lista è vuota, chiude l’anteprima. La scelta rispetta il filtro della lista e conserva una selezione diversa effettuata durante uno spostamento.

La lettura del messaggio e il caricamento della lista hanno richieste indipendenti. Il contenuto viene mostrato prima della conferma del server per lo stato letto; il pallino blu scompare dopo la conferma. Cambiare messaggio annulla il download precedente ancora in corso, mentre la marcatura dei messaggi già aperti prosegue in sottofondo. Un risultato tardivo non ripristina lo stato letto precedente o una mail già eliminata.

Le operazioni di ricezione hanno un limite totale di 120 secondi e un timeout di 25 secondi per la singola attesa del server. L’annullamento chiude la relativa connessione e interrompe le attese; i risultati delle modifiche alla posta restano distinti da quelli della lettura.

## Caricamento e salvataggio

Le connessioni IMAP vengono riutilizzate, con un massimo di due operazioni simultanee per account. Prima del riuso viene verificata la sessione; quelle non valide vengono sostituite prima di eseguire il comando richiesto. Le sessioni inattive vengono chiuse dopo circa un minuto. I cambi di profilo o password invalidano le connessioni precedenti.

Durante la sessione, una cache in memoria riusa il contenuto e l’analisi dei messaggi già aperti. Il budget stimato è di 64 MiB; gli elementi più vecchi vengono rimossi quando serve spazio. La cache non crea nuove copie della posta su disco e viene persa alla chiusura dell’app.

L’arrivo unificato e il caricamento delle cartelle interrogano fino a tre account in parallelo. La posta già disponibile può essere letta e gestita mentre gli altri account rispondono. **Carica altri 50** aggiunge le intestazioni mancanti, conservando quelle già caricate.

Quando le cartelle di un account sono già note, l’aggiornamento della lista consulta direttamente i messaggi. Usa **Aggiorna cartelle** nella barra laterale se hai aggiunto, rinominato o rimosso una cartella dalla webmail. Le pagine successive della stessa ricerca riusano anche l’elenco delle cartelle ancora da esaminare.

La ricerca locale e quella remota procedono in parallelo. **Carica altri risultati** continua la ricerca dalle pagine precedenti e riprova le cartelle che hanno dato errore. I risultati vengono ordinati per data fra quelli caricati; altre cartelle o pagine possono aggiungere messaggi più recenti. Anche una pagina senza corrispondenze può offrire il pulsante per continuare quando rimangono messaggi da esaminare.

**Mostra conversazione**, sotto l’email, avvia la ricerca dei messaggi collegati. Le ricerche già completate vengono riutilizzate durante la sessione. Per mantenere il lavoro limitato, una ricerca si ferma a 200 messaggi o 50 interrogazioni; in quel caso mostra che la conversazione è parziale.

Le modifiche alle bozze vengono accorpate dopo circa mezzo secondo di pausa nella digitazione e scritte in sottofondo. **Chiudi**, **Invia** e l’uscita dall’app salvano subito gli ultimi cambiamenti. Una scrittura tardiva non può sovrascrivere lo stato di un invio o ricreare una bozza scartata.

Per POP3 e gli archivi locali, l’elenco usa le intestazioni senza analizzare preventivamente tutti gli allegati. L’indicatore **…** segnala che gli allegati saranno verificati all’apertura. Se il server POP3 non supporta TOP, resta necessario leggere il messaggio completo; la ricerca nel corpo può richiedere il download dei messaggi pertinenti.

In **Modifica profilo → Verifica e inviati** puoi scegliere esplicitamente le cartelle **Spam**, **Cestino** e **Archivio**, oppure lasciare il rilevamento automatico. Gli errori IMAP, POP3 e SMTP riportano informazioni utili sul rifiuto o sulla connessione.

## Spam e falsi positivi

Con un messaggio IMAP aperto, **Spam** chiede se bloccare solo il mittente o il dominio esatto e sposta il messaggio nella cartella Spam dell’account. Anche **Messaggio → Sposta in → Spam** apre questa scelta. La cartella deve essere già presente e riconoscibile dal server; usa **Aggiorna cartelle** se manca.

Le regole sono salvate sul Mac per account, server e utente. Dopo **Aggiorna** nella INBOX o nell’arrivo unificato, MailGeek mostra la posta e avvia il filtro in sottofondo: cerca nell’intera INBOX i mittenti bloccati e li sposta in Spam. È prevista una sola scansione per account alla volta, con almeno un minuto fra le scansioni automatiche completate. La ricerca globale, la consultazione delle altre cartelle e **Carica altri 50** non avviano nuove scansioni. Il dominio deve coincidere esattamente: sottodomini e domini simili non vengono inclusi. L’app non applica regole mentre è chiusa e non aggiorna le liste della webmail.

La barra di stato indica **Filtro antispam…** durante il lavoro. Se il filtro fallisce, la posta resta consultabile e appare **Antispam: attenzione**, con **Dettagli…** e **Riprova filtro**. La riprova manuale non deve attendere il minuto previsto per le scansioni automatiche.

**Non è spam** consente il singolo mittente, anche se il dominio è bloccato. Se il messaggio è nella cartella Spam, lo riporta in Arrivo. Il prefisso iniziale `***SPAM***` sparisce dall’oggetto mostrato in MailGeek e dalle nuove risposte e dagli inoltri per quel mittente; sorgente ed esportazione EML conservano il messaggio originale. Scegliere successivamente **Spam → Tutto il dominio** sostituisce le precedenti eccezioni individuali di quel dominio.

Apri **Archivio e profili → Regole antispam…** per vedere e rimuovere i blocchi e i mittenti consentiti. La rimozione di una regola non sposta automaticamente i messaggi già classificati.

MailGeek comunica anche la classificazione tramite i [marcatori IMAP standard `$Junk` e `$NotJunk`](https://www.iana.org/assignments/imap-jmap-keywords/), quando il server ne dichiara il supporto persistente. La barra di stato distingue la classificazione comunicata da quella non supportata. L’eventuale apprendimento del filtro e le liste condivise dipendono dal provider; non viene inviata una segnalazione email a terzi. Gli account POP3 e gli archivi locali non supportano questi comandi.

Lo svuotamento automatico dopo 48 ore non è ancora gestito da MailGeek: resta da definire se è già effettuato dal provider o deve essere aggiunto all’app.

## Archivio e dati personali

L’app funziona anche senza un archivio preesistente. Se vuoi leggere messaggi locali, scegli **File → Apri archivio…**. L’importazione di profili INI è facoltativa e non pubblica i dati.

Il repository contiene sorgenti, risorse grafiche, test sintetici e documentazione. L’archivio `Save/`, i file INI e i pacchetti compilati restano esclusi da Git tramite [.gitignore](.gitignore). I dati locali già presenti sul Mac non vengono rimossi dalla pubblicazione.

Se l’archivio salvato si trova su un disco scollegato o non è più leggibile, MailGeek mostra un avviso nella lista con il percorso e i pulsanti **Riprova** e **Apri archivio…**. Il percorso precedente rimane salvato finché un altro archivio scelto non viene letto con successo. La presenza di una cartella Save accanto all’app non sostituisce automaticamente una scelta precedente.

L’app usa l’identificativo **local.gm.MailGeek** e le nuove voci del Portachiavi hanno etichetta **MailGeek**. Le nuove bozze e le copie locali degli allegati sono conservate in Application Support/MailGeek, secondo la gestione dell’app.

### Passaggio dalle versioni fino alla 1.1.3

Prima di aprire la nuova versione, chiudi MailGeek con **⌘Q** ed esegui dalla cartella del progetto:

```sh
bash Migration/migrate.sh
open mailgeek.app
```

Lo strumento esterno trasferisce profili, firme, contatti, preferenze e password alla nuova identità. Conserva gli originali e le voci già presenti nella nuova destinazione; non modifica Save, INI o bozze. Le password passano solo in memoria e nel Portachiavi, senza file intermedi o stampa nel terminale. Se macOS rifiuta l’accesso, il trasferimento si interrompe prima di copiare le preferenze: puoi riprovare.

Durante questo passaggio macOS può ancora mostrare il nome della vecchia voce da leggere. Il migratore è separato e non viene incluso in mailgeek.app; l’app aggiornata non accede al vecchio servizio. Per una nuova installazione il passaggio non serve. Dettagli nella [guida del trasferimento](Migration/README.md).

## Verifiche

Dalla cartella principale:

```sh
./Mac/check.sh
```

Il comando esegue **44 gruppi di controlli** con messaggi sintetici e sessioni IMAP, POP3 e SMTP simulate. Non richiede un account email reale. Copre anche migrazione dell’identità con credenziali simulate, caricamento e cache delle cartelle indipendenti dalla vista, recupero dell’archivio, profili, firme, persistenza delle bozze, MIME, nomi degli allegati, ricerca, conversazioni, selezione multipla, avviso per l’allegato mancante e protezioni delle copie pendenti.

Verifiche di sviluppo dell’8 dicembre 2026: suite superata su macOS 27.2.1 / Apple Silicon, build universale e firma ad hoc verificate. Il pacchetto Intel è stato compilato ma non eseguito su un Mac Intel. I dialoghi grafici recenti richiedono ancora un collaudo manuale.

Verifica del 10 dicembre 2026: superati anche i controlli sintetici su blocchi per mittente/dominio, eccezioni, applicazione delle regole all’aggiornamento, classificazione IMAP, ripristino, persistenza e rifiuti del server. Verificata anche la marcatura automatica come letto all’apertura in Arrivo, cartelle, ricerca e arrivo unificato, con mantenimento dopo Aggiorna. Se il server rifiuta la marcatura, il messaggio rimane leggibile, il pallino resta visibile e viene mostrato un avviso. Verificata inoltre la selezione dopo cancellazione o spostamento nel Cestino: riga successiva, ultima riga, lista vuota, filtri, arrivo unificato, errori del server e selezione cambiata durante lo spostamento. I nuovi comportamenti richiedono ancora un collaudo grafico e con il provider reale.

Verifica dell’11 dicembre 2026: superati tutti i 28 gruppi di controlli, comprese le regressioni per richieste indipendenti, conferme di cancellazione dopo un cambio di vista, anteprima prima di Seen, letture obsolete annullate, antispam indipendente con errori separati e riprova, snapshot tardivi e limiti temporali delle connessioni. Le prove usano server e dati sintetici. Resta da eseguire il collaudo grafico e con il provider reale.

Verifica delle ottimizzazioni dell’11 dicembre 2026: superati tutti i 37 gruppi di controlli, inclusi cache, pool e scadenza delle connessioni, copia degli inviati senza reinvio SMTP, paginazione IMAP/POP3 e ricerca globale, account in parallelo, scritture delle bozze accorpate e protette, fallback COPY con UIDPLUS e conversazioni limitate. I controlli usano dati sintetici e server simulati; resta il collaudo grafico e con MXroute.

Il [report delle dieci correzioni](Mac/README.md#report-delle-correzioni--8-dicembre-2026) descrive i problemi affrontati, le soluzioni e le prove.

## Richiesta del Portachiavi

Se compare **Accesso al Portachiavi non riuscito (-67049)**, chiudi completamente MailGeek con **⌘Q** e riapri la copia aggiornata. L’errore riguarda il riconoscimento del codice dell’app e può comparire quando viene ricompilata o sostituita mentre è aperta. Prima di ricompilare o sostituire l’app, chiudila. Se persiste anche dopo la riapertura, verifica la firma della copia utilizzata; non cancellare le password salvate per tentare di risolverlo.

Una richiesta di macOS per accedere alle password degli account è un’autorizzazione del Portachiavi. Il campo richiede la password del Portachiavi login, normalmente quella di accesso al Mac. Per la copia dell’app che hai compilato, **Sempre** autorizza gli accessi successivi; **Consenti** autorizza il singolo accesso. Una modifica dell’app può far richiedere nuovamente il consenso: [guida Apple](https://support.apple.com/guide/keychain-access/if-a-trusted-app-asks-for-keychain-access-kyca1331/mac).

## Limiti attuali

- **OAuth2 non è supportato.** MailGeek usa l’autenticazione con nome utente e password, comprese le password specifiche per app quando ammesse dal provider. Per MXroute, la [guida ufficiale](https://docs.mxroute.com/docs/quick-setup.html) prevede l’indirizzo email completo e la password della casella, con IMAP 993 e SMTP 465 su SSL/TLS: questa configurazione non richiede OAuth2. I provider che richiedono esclusivamente OAuth2 non sono compatibili con MailGeek.
- La ricezione IMAP/POP3 usa TLS diretto; STARTTLS è disponibile solo per SMTP.
- Il compositore invia testo semplice. Le email HTML ricevute vengono visualizzate tramite WebKit di macOS.
- Le immagini incorporate nel corpo HTML sono escluse dagli inoltri di testo; quelle allegate esplicitamente come file rimangono disponibili.
- Lo spostamento IMAP usa MOVE oppure una copia confermata con COPYUID seguita da eliminazione mirata tramite UIDPLUS. Se manca la ricevuta della copia, l’originale viene conservato e va controllata la destinazione prima di riprovare. L’eliminazione mirata richiede UIDPLUS o IMAP4rev2.
- Le risposte remote hanno un limite di 32 MiB. Elenchi POP3 e archivi molto grandi possono richiedere tempo.
- Le copie Inviati di vecchie versioni senza destinazione verificabile sono recuperabili tramite esportazione EML.
- Non sono stati verificati tutti i provider, tutte le versioni macOS compatibili o il runtime Intel.

## Struttura

```text
Mac/Sources/       Interfaccia, posta, protocolli e persistenza
Mac/Resources/     Icona e risorse dell’app
Mac/Tests/         Controlli di regressione con dati sintetici
Mac/Info.plist    Metadati del pacchetto
Mac/build.sh      Build universale e firma ad hoc
Mac/check.sh      Compilazione ed esecuzione dei controlli
Mac/README.md     Guida operativa e report delle correzioni
Migration/        Trasferimento separato dalle versioni precedenti, escluso dall’app
Studio/           Esperienza didattica con messaggi inventati
```

L’[esperienza didattica](Studio/mailgeek-dove-finisce-la-risposta.md) spiega conversazioni, account e differenza tra invio SMTP e copia IMAP usando esempi inventati.

— **t4k · Tools for Knowledge**
