#include "SMTP.h"
#include <curl/curl.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

struct upload { const char *cursor; size_t remaining; };
static size_t read_mail(char *buffer, size_t size, size_t count, void *context) {
    struct upload *mail = context;
    size_t n = size * count;
    if (n > mail->remaining) n = mail->remaining;
    memcpy(buffer, mail->cursor, n);
    mail->cursor += n;
    mail->remaining -= n;
    return n;
}

// Observe the server's authentication result only. Never retain or print traffic.
static int probe_response(CURL *session, curl_infotype kind, char *bytes, size_t count, void *result) {
    (void)session;
    if (kind == CURLINFO_HEADER_IN && count >= 4 && !memcmp(bytes, "235 ", 4))
        *(int *)result = 1;
    return 0;
}
static size_t discard_reply(char *data, size_t size, size_t count, void *context) {
    (void)data; (void)context;
    return size * count;
}

int deliver_mail(const char *url, const char *user, const char *password,
                 const char *sender, const char *recipients, const char *message,
                 char *error, size_t capacity) {
    CURL *session = curl_easy_init();
    struct curl_slist *addresses = NULL;
    char *list = strdup(recipients), *state = NULL;
    CURLcode code = CURLE_OUT_OF_MEMORY;
    int uncertain = 0;
    if (capacity > 0) error[0] = 0;
    if (!session || !list) goto done;
    for (char *p = strtok_r(list, "\n", &state); p; p = strtok_r(NULL, "\n", &state)) {
        struct curl_slist *added = curl_slist_append(addresses, p);
        if (!added) goto done;
        addresses = added;
    }
    struct upload mail = {message, message ? strlen(message) : 0};
    int authenticated = 0;
#define SET(option, value) if ((code = curl_easy_setopt(session, option, value)) != CURLE_OK) goto done
    SET(CURLOPT_URL, url);
    SET(CURLOPT_PROXY, "");
    SET(CURLOPT_USE_SSL, (long)CURLUSESSL_ALL);
    SET(CURLOPT_CONNECTTIMEOUT, 20L);
    /* Il limite totale cresce con la dimensione: 120 s più il tempo di caricamento a 16 KiB/s.
       Un limite fisso interrompeva gli allegati grandi sulle linee lente. */
    SET(CURLOPT_TIMEOUT, 120L + (long)(mail.remaining / 16384));
    /* Una linea ferma viene comunque riconosciuta: meno di 1 byte/s per 120 s. */
    SET(CURLOPT_LOW_SPEED_LIMIT, 1L);
    SET(CURLOPT_LOW_SPEED_TIME, 120L);
    SET(CURLOPT_NOSIGNAL, 1L);
    if (capacity >= CURL_ERROR_SIZE) { SET(CURLOPT_ERRORBUFFER, error); }
    if (*user) {
        SET(CURLOPT_USERNAME, user);
        SET(CURLOPT_PASSWORD, password);
    }
    if (message) {
        SET(CURLOPT_MAIL_FROM, sender);
        SET(CURLOPT_MAIL_RCPT, addresses);
        SET(CURLOPT_READFUNCTION, read_mail);
        SET(CURLOPT_READDATA, &mail);
        SET(CURLOPT_UPLOAD, 1L);
    } else {
        SET(CURLOPT_CUSTOMREQUEST, "NOOP");
        SET(CURLOPT_WRITEFUNCTION, discard_reply);
        SET(CURLOPT_DEBUGFUNCTION, probe_response);
        SET(CURLOPT_DEBUGDATA, &authenticated);
        SET(CURLOPT_VERBOSE, 1L);
    }
    code = curl_easy_perform(session);
    if (!message && *user && code == CURLE_OK && !authenticated) code = CURLE_LOGIN_DENIED;
    /* L'esito è incerto solo se tutto il messaggio è stato consegnato alla libreria: con una
       parte ancora da caricare il server non può averlo accettato, ed è un errore certo. */
    if (message && code != CURLE_OK && mail.cursor != message && mail.remaining == 0) {
        long reply = 0;
        curl_easy_getinfo(session, CURLINFO_RESPONSE_CODE, &reply);
        uncertain = reply < 400 || reply >= 600;
    }
done:
    if (code != CURLE_OK && capacity > 0 && !error[0]) snprintf(error, capacity, "%s", curl_easy_strerror(code));
    if (session) curl_easy_cleanup(session);
    curl_slist_free_all(addresses);
    free(list);
    return uncertain ? -1 : code == CURLE_OK;
}
