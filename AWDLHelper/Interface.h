#include <stdbool.h>
#include <net/if.h>
#include <net/net_kev.h>
#include <sys/ioctl.h>
#include <sys/kern_event.h>
#include <sys/socket.h>
#include <unistd.h>

// Preserve the current flags and only change IFF_UP on the AWDL interface.
static inline int SLAWDLRead(int fd) {
    struct ifreq req = { .ifr_name = "awdl0" };
    if (ioctl(fd, SIOCGIFFLAGS, &req) < 0) return -1;
    return (req.ifr_flags & IFF_UP) != 0;
}

static inline int SLAWDLSet(int fd, bool up) {
    struct ifreq req = { .ifr_name = "awdl0" };
    if (ioctl(fd, SIOCGIFFLAGS, &req) < 0) return -1;
    if (up) req.ifr_flags |= IFF_UP;
    else req.ifr_flags &= ~IFF_UP;
    return ioctl(fd, SIOCSIFFLAGS, &req);
}

static inline int SLOpenLinkEvents(void) {
    int fd = socket(PF_SYSTEM, SOCK_RAW, SYSPROTO_EVENT);
    if (fd < 0) return -1;
    struct kev_request filter = { KEV_VENDOR_APPLE, KEV_NETWORK_CLASS, KEV_DL_SUBCLASS };
    if (ioctl(fd, SIOCSKEVFILT, &filter) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}
