<p align="center">
  <img src="Mac/Resources/MailGeek.png" alt="Icona MailGeek con geco verde" width="160" height="160">
</p>

# MailGeek per macOS

Un client email nativo per leggere, cercare e organizzare la posta sul Mac. Interfaccia in italiano, ricezione IMAP e POP3, invio SMTP e archivio locale.

**Versione 1.1.1** · **macOS 13+** · **Apple Silicon e Intel** · Swift / SwiftUI / AppKit

MailGeek appartiene alla famiglia **t4k — Tools for Knowledge**. L’integrazione nella futura suite t4k Office è in progettazione; questo repository contiene l’applicazione autonoma.

## Funzioni

| Area | Cosa puoi fare |
|---|---|
| Account | Configurare profili IMAP e POP3 e un server SMTP con TLS diretto o STARTTLS. |
| Lettura | Consultare cartelle, messaggi di testo e HTML, sorgente originale e allegati. Le immagini esterne richiedono il consenso per il messaggio. |
| Conversazioni | Ritrovare messaggi collegati dalle intestazioni nelle cartelle IMAP, anche oltre la pagina visibile. |
| Ricerca | Cercare nella posta remota, nell’archivio locale e nelle bozze, con filtri per account, mittente, date e allegati. |
| Arrivo unificato | Consultare gli account attivi in un elenco comune e rispondere con il profilo e la firma corrispondenti. |
| Composizione | Scrivere, rispondere e inoltrare email di testo semplice; scegliere se includere gli allegati negli inoltri. |
| Bozze e firme | Riprendere bozze salvate sul Mac e conservare copie locali degli allegati e firme per profilo. |
| Inviati | Completare una copia IMAP fallita senza ripetere l’invio SMTP, verificando la destinazione originale; esportare il messaggio già inviato in EML. |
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

## Archivio e dati personali

L’app funziona anche senza un archivio preesistente. Se vuoi leggere messaggi locali, scegli **File → Apri archivio…**. L’importazione di profili INI è facoltativa e non pubblica i dati.

Il repository contiene sorgenti, risorse grafiche, test sintetici e documentazione. L’archivio `Save/`, i file INI e i pacchetti compilati restano esclusi da Git tramite [.gitignore](.gitignore). I dati locali già presenti sul Mac non vengono rimossi dalla pubblicazione.

Gli identificativi tecnici storici restano stabili per conservare l’accesso alle preferenze e alle password già salvate. Le nuove bozze e le copie locali degli allegati sono conservate in Application Support/MailGeek, secondo la gestione dell’app.

## Verifiche

Dalla cartella principale:

```sh
./Mac/check.sh
```

Il comando esegue **18 gruppi di controlli** con messaggi sintetici e sessioni IMAP, POP3 e SMTP simulate. Non richiede un account email reale. Copre anche profili, firme, persistenza delle bozze, MIME, nomi degli allegati, ricerca, conversazioni e protezioni delle copie pendenti.

Verifiche di sviluppo dell’8 dicembre 2026: suite superata su macOS 27.2.1 / Apple Silicon, build universale e firma ad hoc verificate. Il pacchetto Intel è stato compilato ma non eseguito su un Mac Intel. I dialoghi grafici recenti richiedono ancora un collaudo manuale.

Il [report delle dieci correzioni](Mac/README.md#report-delle-correzioni--8-dicembre-2026) descrive i problemi affrontati, le soluzioni e le prove.

## Limiti attuali

- L’autenticazione supporta password e password specifiche per app; OAuth2 non è implementato.
- Il compositore invia testo semplice. Le email HTML ricevute vengono visualizzate tramite WebKit di macOS.
- Le immagini incorporate nel corpo HTML sono escluse dagli inoltri di testo; quelle allegate esplicitamente come file rimangono disponibili.
- Lo spostamento IMAP richiede MOVE; l’eliminazione mirata richiede UIDPLUS o IMAP4rev2.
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
Studio/           Esperienza didattica con messaggi inventati
```

L’[esperienza didattica](Studio/mailgeek-dove-finisce-la-risposta.md) spiega conversazioni, account e differenza tra invio SMTP e copia IMAP usando esempi inventati.

— **t4k · Tools for Knowledge**
