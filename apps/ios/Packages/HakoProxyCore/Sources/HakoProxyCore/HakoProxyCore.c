#include "HakoProxyCore.h"
#include <hev-socks5-tunnel.h>
int32_t hako_proxy_core_run(const unsigned char *config, unsigned int length, int fd) {
    return hev_socks5_tunnel_main_from_str(config, length, fd);
}
void hako_proxy_core_stop(void) { hev_socks5_tunnel_quit(); }
