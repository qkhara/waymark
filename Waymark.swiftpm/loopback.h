#ifndef LOOPBACK_H
#define LOOPBACK_H

#include <stdint.h>

int loopback_start(const char *app_private_b64, const char *phone_public_b64, unsigned int port);
void loopback_stop(void);

#endif
