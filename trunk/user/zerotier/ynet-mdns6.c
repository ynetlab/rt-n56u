/* SPDX-License-Identifier: GPL-2.0-or-later */
#define _GNU_SOURCE
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <sys/time.h>
#include <sys/ioctl.h>
#include <syslog.h>
#include <unistd.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include <errno.h>
#include <poll.h>
#include <time.h>
#define N 8
#define CACHE 128
static struct { unsigned idx; int joined; const char *name; uint64_t epoch,last_error; unsigned count; } ports[N];
static struct { uint64_t hash; unsigned idx; uint64_t ms; } seen[CACHE];
static uint64_t now_ms(void) {
    struct timespec t;
    if(clock_gettime(CLOCK_MONOTONIC,&t)) return 0;
    return (uint64_t)t.tv_sec*1000+(unsigned)t.tv_nsec/1000000;
}
static void report(int i,const char *what) {
    uint64_t now=now_ms();
    if(!ports[i].last_error||now-ports[i].last_error>=30000) {
        syslog(LOG_WARNING,"%s: %s: %s",ports[i].name,what,strerror(errno));
        ports[i].last_error=now?now:1;
    }
}
static unsigned up_index(int fd,const char *name) {
    struct ifreq r;
    if(strlen(name)>=IFNAMSIZ)return 0;
    memset(&r,0,sizeof(r));strcpy(r.ifr_name,name);
    if(ioctl(fd,SIOCGIFFLAGS,&r)||!(r.ifr_flags&IFF_UP)||!(r.ifr_flags&IFF_MULTICAST))return 0;
    return if_nametoindex(name);
}
static unsigned pos;
static uint64_t hash(const unsigned char *p, size_t n) {
    uint64_t h=1469598103934665603ULL;
    while(n--) {h^=*p++; h*=1099511628211ULL;} return h;
}
/* Validate the outer DNS layout before reflection. Compression pointers
 * must point backwards; embedded RR-specific RDATA is preserved verbatim. */
static unsigned u16(const unsigned char *p) {return ((unsigned)p[0]<<8)|p[1];}
static int skip_name(const unsigned char *p,size_t n,size_t *off) {
    size_t x=*off; unsigned l;
    while(x<n) {
        l=p[x++];
        if(!l){*off=x;return 1;}
        if((l&0xc0)==0xc0){
            if(x>=n||(((size_t)(l&63)<<8)|p[x])>=x-1)return 0;
            *off=x+1;return 1;
        }
        if(l>63||x+l>n)return 0;
        x+=l;
    }
    return 0;
}
static int qm(unsigned char *p,size_t n) {
    size_t x=12;unsigned q,rr,len;
    if(n<12||(p[2]&0x78)||(p[3]&0x0f))return 0;
    q=u16(p+4);rr=u16(p+6)+u16(p+8)+u16(p+10);
    while(q--){
        if(!skip_name(p,n,&x)||x+4>n)return 0;
        if(!(p[2]&0x80))p[x+2]&=0x7f; /* multicast replies, not legacy unicast */
        x+=4;
    }
    while(rr--){
        if(!skip_name(p,n,&x)||x+10>n)return 0;
        len=u16(p+x+8);x+=10;
        if(x+len>n)return 0;
        x+=len;
    }
    return x==n;
}
int main(int argc,char **argv) {
    int fd,one=1,zero=0,ttl=255,i,j,k;
    struct sockaddr_in6 addr,group,src;
    struct pollfd poller;
    unsigned char data[9000],control[128],sendctl[CMSG_SPACE(sizeof(struct in6_pktinfo))];
    if(argc<3||argc>N+1)return 2;
    openlog("ynet-mdns6",LOG_PID,LOG_DAEMON);
    for(i=0;i<argc-1;i++)ports[i].name=argv[i+1];
    fd=socket(AF_INET6,SOCK_DGRAM,0);if(fd<0)return 1;
    if(setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one))||
       setsockopt(fd,IPPROTO_IPV6,IPV6_V6ONLY,&one,sizeof(one))||
       setsockopt(fd,IPPROTO_IPV6,IPV6_RECVPKTINFO,&one,sizeof(one))||
       setsockopt(fd,IPPROTO_IPV6,IPV6_RECVHOPLIMIT,&one,sizeof(one))||
       setsockopt(fd,IPPROTO_IPV6,IPV6_MULTICAST_HOPS,&ttl,sizeof(ttl))||
       setsockopt(fd,IPPROTO_IPV6,IPV6_MULTICAST_LOOP,&zero,sizeof(zero)))return 1;
    memset(&addr,0,sizeof(addr));addr.sin6_family=AF_INET6;addr.sin6_port=htons(5353);
    if(bind(fd,(struct sockaddr*)&addr,sizeof(addr)))return 1;
    group=addr;inet_pton(AF_INET6,"ff02::fb",&group.sin6_addr);
    poller.fd=fd;poller.events=POLLIN;
    for(;;) {
        for(i=0;i<argc-1;i++){
            unsigned idx=up_index(fd,ports[i].name);struct ipv6_mreq m;
            memset(&m,0,sizeof(m));m.ipv6mr_multiaddr=group.sin6_addr;
            if(ports[i].joined&&ports[i].idx!=idx){
                m.ipv6mr_interface=ports[i].idx;setsockopt(fd,IPPROTO_IPV6,IPV6_LEAVE_GROUP,&m,sizeof(m));ports[i].joined=0;
            }
            ports[i].idx=idx;
            if(idx&&!ports[i].joined){m.ipv6mr_interface=idx;if(!setsockopt(fd,IPPROTO_IPV6,IPV6_JOIN_GROUP,&m,sizeof(m)))ports[i].joined=1;else report(i,"join failed");}
        }
        if(poll(&poller,1,2000)<=0)continue;
        {
            struct msghdr msg;struct iovec io;struct cmsghdr *c;
            unsigned idx=0;int rttl=-1,mcast=0;ssize_t len;uint64_t h;uint64_t now=now_ms();
            memset(&msg,0,sizeof(msg));io.iov_base=data;io.iov_len=sizeof(data);
            msg.msg_name=&src;msg.msg_namelen=sizeof(src);msg.msg_iov=&io;msg.msg_iovlen=1;
            msg.msg_control=control;msg.msg_controllen=sizeof(control);
            len=recvmsg(fd,&msg,0);
            if(len<12||(msg.msg_flags&(MSG_TRUNC|MSG_CTRUNC))||src.sin6_port!=htons(5353))continue;
            for(c=CMSG_FIRSTHDR(&msg);c;c=CMSG_NXTHDR(&msg,c)){
                if(c->cmsg_level!=IPPROTO_IPV6)continue;
                if(c->cmsg_type==IPV6_PKTINFO){struct in6_pktinfo *p=(void*)CMSG_DATA(c);idx=p->ipi6_ifindex;mcast=!memcmp(&p->ipi6_addr,&group.sin6_addr,16);}
                if(c->cmsg_type==IPV6_HOPLIMIT)memcpy(&rttl,CMSG_DATA(c),sizeof(rttl));
            }
            if(!mcast||rttl!=255)continue;
            for(i=0;i<argc-1;i++)if(ports[i].joined&&ports[i].idx==idx)break;
            if(i==argc-1||!now||!qm(data,len))continue;
            if(ports[i].epoch!=now/1000){ports[i].epoch=now/1000;ports[i].count=0;}
            if(ports[i].count++>=64)continue;
            h=hash(data,len);
            for(k=0;k<CACHE;k++)if(seen[k].hash==h&&now>=seen[k].ms&&now-seen[k].ms<=(seen[k].idx==idx?150:1500))break;
            if(k<CACHE)continue;
            seen[pos].hash=h;seen[pos].idx=idx;seen[pos].ms=now;pos=(pos+1)%CACHE;
            for(j=0;j<argc-1;j++){
                struct msghdr out;struct in6_pktinfo *p;
                if(!ports[j].joined||ports[j].idx==idx)continue;
                if((strncmp(ports[i].name,"zt",2)==0)==(strncmp(ports[j].name,"zt",2)==0))continue;
                memset(&out,0,sizeof(out));memset(sendctl,0,sizeof(sendctl));io.iov_len=len;
                group.sin6_scope_id=ports[j].idx;
                out.msg_name=&group;out.msg_namelen=sizeof(group);out.msg_iov=&io;out.msg_iovlen=1;
                out.msg_control=sendctl;out.msg_controllen=sizeof(sendctl);
                c=CMSG_FIRSTHDR(&out);c->cmsg_level=IPPROTO_IPV6;c->cmsg_type=IPV6_PKTINFO;c->cmsg_len=CMSG_LEN(sizeof(*p));
                p=(void*)CMSG_DATA(c);p->ipi6_ifindex=ports[j].idx;
                if(sendmsg(fd,&out,0)<0)report(j,"send failed");
            }
        }
    }
}
