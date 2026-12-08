---
titolo: La mail è arrivata. Dove trovo la mia risposta?
tipo: Esperienza
livello: Superiori
sintesi: Segui un messaggio tra due caselle e scopri come un programma collega le risposte, sceglie la firma e cerca nel testo.
---
<!-- Scheda per la biblioteca Efix ricavata dalla sessione MailGeek del 6–7 dicembre 2026. Tutti i messaggi della missione sono inventati. -->

## Una mail, due verifiche

Durante la costruzione di MailGeek per Mac abbiamo inviato una mail di prova. Il destinatario ha risposto. La consegna era quindi riuscita, ma nella cartella Inviati mancava il messaggio originale. Come potevano essere vere entrambe le cose?

SMTP si occupa di consegnare la posta in uscita al server. Una casella IMAP permette al programma di leggere e organizzare i messaggi sul server. A seconda del provider, la copia in Inviati viene salvata dal servizio oppure dal programma di posta. MailGeek tiene distinti i due esiti. Se il server ha accettato il messaggio e la copia fallisce, **Completa copia** riprova la sola archiviazione. Che cosa rischieresti di far ricevere al destinatario premendo di nuovo **Invia**?

## Missione per le medie · Ricostruisci lo scambio

Prendi quattro foglietti. Copia una riga della tabella su ciascuno. I codici sono etichette inventate per l’esercizio.

| Foglietto | Casella e cartella | Oggetto | Codice del messaggio | Risponde a | Testo |
|---|---|---|---|---|---|
| A | Scienze · Inviati | Prova | A1 | — | Il sensore funziona? |
| B | Scienze · Arrivo | Re: Prova | B1 | A1 | Il sensore misura 18 gradi. |
| C | Teatro · Arrivo | Prova | C1 | — | Ci vediamo sul palco alle tre. |
| D | Scienze · Inviati | Re: Prova | D1 | B1 | Registro il risultato. |

1. Metti vicini i foglietti che appartengono alla stessa conversazione. Disegna una freccia da ogni risposta al suo messaggio precedente.
2. Cerca «18 gradi». Quale foglietto trovi? Spiega perché ti serve leggere anche il corpo della mail.
3. Immagina di aprire B da **Arrivo unificato**, dove compaiono Scienze e Teatro. Scrivi quale mittente e quale firma ti aspetti scegliendo **Rispondi**.

Per controllarti, segui la catena D → B → A. C resta separato anche se ha lo stesso oggetto di A. La frase cercata compare nel corpo di B. La risposta parte da Scienze con la firma di Scienze.

## Missione per le superiori · Metti alla prova la regola

Nel messaggio reale il codice di A si chiama `Message-ID`. B usa `In-Reply-To` per indicare il messaggio a cui risponde e può usare `References` per conservare la catena. Nell’elenco IMAP c’è anche un numero assegnato dalla cartella, chiamato UID. Due caselle possono assegnare lo stesso UID a messaggi diversi.

Assegna il numero 97 sia a B sia a C. Chiedi all’AI «Il mio lettore ha aperto il messaggio 97. Quali dati gli servono per rispondere dalla casella giusta? Proponi una prova che faccia emergere uno scambio di account». Confronta la proposta con i foglietti. Un test ripetibile seleziona B, controlla il suo testo e verifica il mittente e la firma prima dell’invio. Ripeti con C. Per ritrovare un messaggio IMAP, Geek conserva account, cartella e UID insieme alla versione degli identificativi della cartella, chiamata UIDVALIDITY.

## Dal quaderno al lettore

- **Cerca in tutta la posta.** Prevedi cosa succede cercando una frase che compare solo nel corpo del cinquantunesimo messaggio. Con IMAP Geek chiede al server di cercare anche oltre la pagina visibile. Con POP3 deve leggere i messaggi per cercare nel testo. Annota quale prova faresti con una casella lenta.
- **Mostra immagini.** Una ricevuta HTML può contenere un logo allegato alla mail e una foto da scaricare da un sito. Quale dei due richiede una connessione a quel sito? Geek può mostrare il logo incorporato subito. Per la foto esterna decide chi legge, messaggio per messaggio.
- **Annulla spostamento.** Sposta un foglietto da Arrivo a Cestino e assegnagli un nuovo numero. Quali dati devi annotare per rimetterlo al suo posto? Quando il server comunica il nuovo identificativo, Geek può ripristinare il messaggio nella cartella di origine.

## Che cosa abbiamo verificato

Con due caselle simulate, i test hanno assegnato lo stesso UID a messaggi diversi e verificato la scelta del testo, del mittente e della firma. Altre prove hanno controllato ricerca, conversazioni dopo la riapertura, spostamento nel Cestino e preparazione dell’HTML con immagini esterne disattivate. Con una casella vera l’autore ha verificato invio, risposta e presenza della copia in Inviati. Il controllo visivo della nuova vista HTML sul Mac e la prova delle nuove funzioni con il provider restano da eseguire.

Che cosa ha imparato da questa prova?
