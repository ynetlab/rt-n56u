#!/usr/bin/env python3
"""Apply the reviewed TAP fix to the pinned ZeroTier 1.16.2 source."""
import pathlib
import shutil
import sys

root = pathlib.Path(sys.argv[1])
path = root / "osdep/LinuxEthernetTap.cpp"
src = path.read_text()

def replace_once(old, new):
    global src
    if src.count(old) != 1:
        raise SystemExit("TAP patch anchor mismatch: " + repr(old[:120]))
    src = src.replace(old, new, 1)

replace_once('#include "LinuxEthernetTap.hpp"', '#include "LinuxEthernetTap.hpp"\n#include "YnetTapCompat.hpp"\n#include <syslog.h>')
start = '\t\t\tif (i == 0) {\n\t\t\t\tstruct ifreq ifr;'
end = '\n\n\t\t\tif (! _run) {'
if src.count(start) != 1 or src.count(end) != 1:
    raise SystemExit("Unexpected TAP worker implementation")
a, b = src.index(start), src.index(end)
if b <= a:
    raise SystemExit("TAP patch order mismatch")
old = src[a:b]
if old.count("SIOCSIFHWADDR") != 2 or old.count("SIOCSIFMTU") != 2 or old.count("SIOCSIFFLAGS") != 1:
    raise SystemExit("Unexpected TAP init ioctl sequence")
src = src[:a] + src[b:]
replace_once('\t(void)::pipe(_shutdownSignalPipe);', r'''	// Configure synchronously. A failed TAP must not look healthy just
	// because the local API and peer transport are still running.
	const int sock = ::socket(AF_INET, SOCK_DGRAM, 0);
	if (sock < 0) {
		const int error = errno;
		::close(_fd);
		throw std::runtime_error(std::string("TAP control socket: ") + strerror(error));
	}
	try {
		unsigned char address[6];
		_mac.copyTo(address, sizeof(address));
		YnetTapCompat::configure(sock, _dev.c_str(), address, _mtu,
			[](int fd, unsigned long op, struct ifreq* req) {
				return ::ioctl(fd, op, req);
			});
		const int flags = ::fcntl(_fd, F_GETFL);
		if (flags < 0 || ::fcntl(_fd, F_SETFL, flags | O_NONBLOCK) < 0)
			throw std::runtime_error(std::string("TAP nonblocking mode: ") + strerror(errno));
	}
	catch (const std::exception& error) {
		::syslog(LOG_ERR, "ynet-zt-tap %s: %s", _dev.c_str(), error.what());
		::close(sock);
		::close(_fd);
		throw;
	}
	catch (...) {
		::close(sock);
		::close(_fd);
		throw;
	}
	::close(sock);
	if (::pipe(_shutdownSignalPipe) < 0) {
		const int error = errno;
		::close(_fd);
		throw std::runtime_error(std::string("TAP shutdown pipe: ") + strerror(error));
	}
	::syslog(LOG_INFO, "ynet-zt-tap %s: verified MAC/MTU and UP, mtu=%u", _dev.c_str(), _mtu);''')
# Prevent an accidental reintroduction of the async setup in this constructor.
ctor = src[src.index("LinuxEthernetTap::LinuxEthernetTap("):src.index("LinuxEthernetTap::~LinuxEthernetTap(")]
assert ctor.count("YnetTapCompat::configure(") == 1
assert ctor.index("YnetTapCompat::configure(") < ctor.index("_rxThreads.push_back")
assert "SIOCSIFHWADDR" not in ctor
shutil.copyfile(pathlib.Path(__file__).with_name("zt-tap-compat.hpp"), path.with_name("YnetTapCompat.hpp"))
path.write_text(src)
print("Applied verified legacy TAP initialization patch to ZeroTier 1.16.2")
