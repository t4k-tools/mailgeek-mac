#ifndef MAILGEEK_SMTP_H
#define MAILGEEK_SMTP_H
#include <stddef.h>
/* 1: accepted, 0: failed, -1: delivery unknown after uploading data. NULL message probes SMTP. */
int deliver_mail(const char *url, const char *user, const char *password,
                 const char *sender, const char *recipients, const char *message,
                 char *error, size_t capacity);
#endif
