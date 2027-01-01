// SPDX-License-Identifier: MPL-2.0
// Padavan Linux 3.4 TAP compatibility: configure Ethernet attributes while
// down, before publishing the interface or starting any data-plane thread.
#ifndef YNET_ZT_TAP_COMPAT_HPP
#define YNET_ZT_TAP_COMPAT_HPP
#include <cerrno>
#include <cstring>
#include <stdexcept>
#include <string>
#include <linux/if.h>
#include <net/if_arp.h>
#include <sys/ioctl.h>

namespace YnetTapCompat {
template <typename Ioctl>
void configure(int sock, const char *name, const unsigned char *mac,
               unsigned int mtu, Ioctl call)
{
    if (std::strlen(name) >= IFNAMSIZ || mtu < 68 || mtu > 65535)
        throw std::runtime_error("invalid TAP interface name or MTU");
    struct ifreq req = {};
    std::memcpy(req.ifr_name, name, std::strlen(name) + 1);
    auto checked = [&](unsigned long op, const char *description) {
        if (call(sock, op, &req) < 0) {
            const int error = errno;
            throw std::runtime_error(std::string(description) + ": " + std::strerror(error));
        }
    };
    checked(SIOCGIFFLAGS, "TAP read flags");
    if (req.ifr_flags & IFF_UP)
        throw std::runtime_error("new TAP unexpectedly already UP");
    req.ifr_hwaddr.sa_family = ARPHRD_ETHER;
    std::memcpy(req.ifr_hwaddr.sa_data, mac, 6);
    checked(SIOCSIFHWADDR, "TAP set MAC while down");
    req.ifr_mtu = static_cast<int>(mtu);
    checked(SIOCSIFMTU, "TAP set MTU while down");
    // ifreq members are a union: read flags again after setting MAC/MTU.
    checked(SIOCGIFFLAGS, "TAP re-read flags");
    req.ifr_flags |= IFF_UP | IFF_MULTICAST;
    checked(SIOCSIFFLAGS, "TAP bring up");
    // Read back rather than re-write on a running 3.4 interface.
    checked(SIOCGIFFLAGS, "TAP verify flags");
    if ((req.ifr_flags & (IFF_UP | IFF_MULTICAST)) != (IFF_UP | IFF_MULTICAST))
        throw std::runtime_error("TAP flags did not take effect");
    checked(SIOCGIFHWADDR, "TAP verify MAC");
    if (req.ifr_hwaddr.sa_family != ARPHRD_ETHER ||
        std::memcmp(req.ifr_hwaddr.sa_data, mac, 6))
        throw std::runtime_error("TAP MAC did not take effect");
    checked(SIOCGIFMTU, "TAP verify MTU");
    if (req.ifr_mtu != static_cast<int>(mtu))
        throw std::runtime_error("TAP MTU did not take effect");
}
}
#endif
