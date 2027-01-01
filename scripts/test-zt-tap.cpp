// SPDX-License-Identifier: GPL-2.0-or-later
// Test the exact helper compiled into ZeroTier, including an old-kernel ioctl
// model and real TAP frame round-trip (native or qemu-user, isolated netns).
#include "zt-tap-compat.hpp"
#include <array>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include <arpa/inet.h>
#include <fcntl.h>
#include <linux/if_ether.h>
#include <linux/if_packet.h>
#include <linux/if_tun.h>
#include <poll.h>
#include <unistd.h>

static const unsigned char mac[6] = {0x02,0x59,0x4e,0x45,0x54,0x01};
static const char name[] = "ztynettest";
static constexpr int mtu = 2800;

struct LegacyKernel {
    short flags = IFF_BROADCAST;
    int actualMtu = 1500;
    unsigned char actualMac[6] = {};
    int failAt = -1;
    bool wrongMtu = false;
    std::vector<unsigned long> ops;
    int operator()(int, unsigned long op, struct ifreq *r) {
        assert(std::strcmp(r->ifr_name, name) == 0);
        ops.push_back(op);
        if (static_cast<int>(ops.size()) == failAt) {
            errno = EIO; return -1;
        }
        switch (op) {
        case SIOCGIFFLAGS: r->ifr_flags = flags; return 0;
        case SIOCSIFHWADDR:
            // Model Padavan eth_mac_addr(): refuses even unchanged MAC after UP.
            if (flags & IFF_UP) { errno = EBUSY; return -1; }
            assert(r->ifr_hwaddr.sa_family == ARPHRD_ETHER);
            std::memcpy(actualMac, r->ifr_hwaddr.sa_data, 6); return 0;
        case SIOCSIFMTU:
            assert(!(flags & IFF_UP)); actualMtu = r->ifr_mtu; return 0;
        case SIOCSIFFLAGS: flags = r->ifr_flags; return 0;
        case SIOCGIFHWADDR:
            r->ifr_hwaddr.sa_family = ARPHRD_ETHER;
            std::memcpy(r->ifr_hwaddr.sa_data, actualMac, 6); return 0;
        case SIOCGIFMTU: r->ifr_mtu = wrongMtu ? 1500 : actualMtu; return 0;
        default: std::abort();
        }
    }
};
static void mockTest()
{
    LegacyKernel k;
    auto configure = [&](LegacyKernel &v) {
        YnetTapCompat::configure(0, name, mac, mtu,
            [&](int fd, unsigned long op, struct ifreq *r) { return v(fd, op, r); });
    };
    configure(k);
    const std::vector<unsigned long> expected = {
        SIOCGIFFLAGS, SIOCSIFHWADDR, SIOCSIFMTU, SIOCGIFFLAGS,
        SIOCSIFFLAGS, SIOCGIFFLAGS, SIOCGIFHWADDR, SIOCGIFMTU
    };
    assert(k.ops == expected);
    assert(k.flags == (IFF_UP | IFF_MULTICAST | IFF_BROADCAST));
    assert(k.actualMtu == mtu && !std::memcmp(k.actualMac, mac, 6));
    for (int i = 1; i <= static_cast<int>(expected.size()); ++i) {
        LegacyKernel fail; fail.failAt = i;
        bool threw = false;
        try { configure(fail); } catch (const std::runtime_error &) { threw = true; }
        assert(threw && static_cast<int>(fail.ops.size()) == i);
    }
    LegacyKernel wrong; wrong.wrongMtu = true;
    bool threw = false;
    try { configure(wrong); } catch (const std::runtime_error &) { threw = true; }
    assert(threw);
    std::puts("PASS legacy EBUSY ordering, ifreq flags, readback and all ioctl failures");
}
static void require(bool ok, const char *msg)
{
    if (!ok) { std::perror(msg); std::exit(1); }
}
using Frame = std::array<unsigned char,60>;
static Frame frame(unsigned char tag)
{
    Frame f{};
    std::memcpy(f.data(), mac, 6);
    std::memcpy(f.data()+6, mac, 6);
    f[11] ^= 1;
    f[12] = 0x88; f[13] = 0xb5;
    f[14] = tag;
    return f;
}
static void receive(int fd, const Frame &expected)
{
    auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(5);
    unsigned char buf[4096];
    while (std::chrono::steady_clock::now() < deadline) {
        struct pollfd p = {fd, POLLIN, 0};
        if (poll(&p, 1, 100) <= 0) continue;
        auto n = read(fd, buf, sizeof(buf));
        if (n == static_cast<ssize_t>(expected.size()) &&
            !std::memcmp(buf, expected.data(), expected.size())) return;
    }
    errno = ETIMEDOUT;
    require(false, "TAP frame readback");
}
static void realTest()
{
    int tap = open("/dev/net/tun", O_RDWR | O_NONBLOCK);
    require(tap >= 0, "open TAP");
    struct ifreq r = {};
    std::strcpy(r.ifr_name, name);
    r.ifr_flags = IFF_TAP | IFF_NO_PI;
    require(ioctl(tap, TUNSETIFF, &r) == 0, "TUNSETIFF");
    int ctl = socket(AF_INET, SOCK_DGRAM, 0);
    require(ctl >= 0, "control socket");
    YnetTapCompat::configure(ctl, name, mac, mtu,
        [](int fd, unsigned long op, struct ifreq *p) { return ioctl(fd, op, p); });
    require(ioctl(ctl, SIOCGIFINDEX, &r) == 0, "ifindex");
    int packet = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
    require(packet >= 0, "packet socket");
    struct sockaddr_ll addr = {};
    addr.sll_family = AF_PACKET;
    addr.sll_protocol = htons(ETH_P_ALL);
    addr.sll_ifindex = r.ifr_ifindex;
    require(bind(packet, reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr)) == 0, "bind packet");
    auto inbound = frame(0x41), outbound = frame(0x42);
    require(write(tap, inbound.data(), inbound.size()) == static_cast<ssize_t>(inbound.size()), "write TAP");
    receive(packet, inbound);
    addr.sll_protocol = htons(0x88b5);
    addr.sll_halen = 6;
    std::memcpy(addr.sll_addr, outbound.data(), 6);
    require(sendto(packet, outbound.data(), outbound.size(), 0,
        reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr)) == static_cast<ssize_t>(outbound.size()), "send Ethernet frame");
    receive(tap, outbound);
    close(packet); close(ctl); close(tap);
    std::puts("PASS real TAP MAC/MTU setup and Ethernet frames in both directions");
}
int main(int argc, char **argv)
{
    mockTest();
    if (argc == 2 && std::strcmp(argv[1], "--real") == 0) realTest();
    else if (argc != 1) return 2;
}
