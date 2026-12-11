# Trasferimento alla nuova identità MailGeek

La versione 1.1.4 usa local.gm.MailGeek per l’app e il Portachiavi. Questo strumento separato conosce l’identificativo precedente ed è escluso da mailgeek.app: serve solo per recuperare i dati esistenti senza cancellarli.

Chiudi tutte le copie di MailGeek con Cmd+Q. Dalla cartella principale del progetto:

```sh
bash Migration/migrate.sh
```

Il comando compila un piccolo strumento locale con i Command Line Tools e lo avvia. macOS può chiedere la password del Portachiavi login per leggere le vecchie credenziali; in quel dialogo il vecchio nome rimane visibile perché identifica la voce originale. Nessuna autorizzazione viene aggirata. Dopo il messaggio di completamento:

```sh
open mailgeek.app
```

Vengono copiati profili, firme, contatti, percorso dell’archivio, aspetto, dimensioni delle colonne e altre preferenze già salvate. Le nuove preferenze esistenti hanno precedenza; profili e firme mancanti vengono aggiunti per ID. Le password già presenti sotto la nuova identità rimangono invariate. Quelle precedenti vengono copiate in nuove voci con servizio local.gm.MailGeek ed etichetta MailGeek, usando le API [Portachiavi di Apple](https://developer.apple.com/documentation/security/secitemadd(_:_:)) e il [dominio delle preferenze](https://developer.apple.com/documentation/foundation/userdefaults/persistentdomain(forname:)).

Le password passano soltanto in memoria e nel Portachiavi, senza stampa o file intermedi. Save, INI e bozze restano al loro posto. Le voci originali e il dominio originale delle preferenze non vengono cancellati. In caso di errore del Portachiavi le nuove preferenze non vengono scritte; le eventuali copie di password già riuscite restano nella nuova destinazione e puoi rieseguire il comando senza duplicarle. Una volta completato, il comando non ripete il trasferimento, evitando di ripristinare account eliminati successivamente. Se hai già cambiato server o utente di un profilo nella nuova app, le vecchie password di quel profilo non vengono copiate: il comando lo segnala e dovrai reinserirle. Non serve eseguirlo nelle installazioni nuove.

Il trasferimento è verificato con dati e credenziali sintetici dalla suite ./Mac/check.sh. Non equivale a una verifica del Portachiavi personale; durante lo sviluppo lo strumento non viene avviato sui dati dell’utente.
