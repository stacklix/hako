#ifndef HAKO_PROXY_CORE_H
#define HAKO_PROXY_CORE_H
#include <stdint.h>
int32_t hako_proxy_core_run(const unsigned char *config, unsigned int length, int fd);
void hako_proxy_core_stop(void);
#endif
