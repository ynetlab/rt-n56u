/* SPDX-License-Identifier: GPL-2.0-or-later */
#define _GNU_SOURCE
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <sys/time.h>
#include <unistd.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include <errno.h>
#include <poll.h>
#include <time.h>
#define N 8
#define CACHE 128
static struct { unsigned idx; int joined; const char *name; } ports[N];
static struct { uint64_t hash; unsigned idx; uint64_t ms; } seen[CACHE];
static uint64_t now_ms(void) { struct timeval t; gettimeofday(&t,NULL); return (uint64_t)t.tv_sec*1000+(unsigned)t.tv_usec/1000; }
static unsigned pos;
static uint64_t hash(const unsigned char *p, size_t n) {
    uint64_t h=1469598103934665603ULL;
    while(n--) {h^=*p++; h*=1099511628211ULL;} return h;
}
/* Clear QU in questions so multicast replies can travel through a reflector.
 * Bounds check compressed labels; never rewrite answer/resource data. */
static int qm(unsigned char *p, size_t n) {
    size_t x=12; unsigned q;
    if(n<12 || (p[2]&0x78) || (p[3]&0x0f)) return 0;
    if(p[2]&0x80) return 1;
    q=((unsigned)p[4]<<8)|p[5];
    while(q--) {
        for(;;) {
            unsigned l;
            if(x>=n) return 0;
            l=p[x++];
            if(!l) break;
            if((l&0xc0)==0xc0) {if(x>=n) return 0; x++; break;}
            if(l>63||x+l>n) return 0;
            x+=l;
        }
        if(x+4>n) return 0;
        p[x+2]&=0x7f; x+=4;
    }
    return 1;
}
int main(int argc,char **argv) {
    int fd,one=1,zero=0,ttl=255,i,j,k;
    struct sockaddr_in6 addr,group,src;
    struct pollfd poller;
    unsigned char data[9000],control[128],sendctl[CMSG_SPACE(sizeof(struct in6_pktinfo))];
    if(argc<3||argc>N+1)return 2;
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
            unsigned idx=if_nametoindex(ports[i].name);struct ipv6_mreq m;
            memset(&m,0,sizeof(m));m.ipv6mr_multiaddr=group.sin6_addr;
            if(ports[i].joined&&ports[i].idx!=idx){
                m.ipv6mr_interface=ports[i].idx;setsockopt(fd,IPPROTO_IPV6,IPV6_LEAVE_GROUP,&m,sizeof(m));ports[i].joined=0;
            }
            ports[i].idx=idx;
            if(idx&&!ports[i].joined){m.ipv6mr_interface=idx;if(!setsockopt(fd,IPPROTO_IPV6,IPV6_JOIN_GROUP,&m,sizeof(m)))ports[i].joined=1;}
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
            if(i==argc-1||!qm(data,len))continue;
            h=hash(data,len);
            for(k=0;k<CACHE;k++)if(seen[k].hash==h&&now>=seen[k].ms&&now-seen[k].ms<=(seen[k].idx==idx?150:1500))break;
            if(k<CACHE)continue;
            seen[pos].hash=h;seen[pos].idx=idx;seen[pos].ms=now;pos=(pos+1)%CACHE;
            for(j=0;j<argc-1;j++){
                struct msghdr out;struct in6_pktinfo *p;
                if(!ports[j].joined||ports[j].idx==idx)continue;
                if(!strncmp(ports[i].name,"zt",2)&&!strncmp(ports[j].name,"zt",2))continue;
                memset(&out,0,sizeof(out));memset(sendctl,0,sizeof(sendctl));io.iov_len=len;
                group.sin6_scope_id=ports[j].idx;
                out.msg_name=&group;out.msg_namelen=sizeof(group);out.msg_iov=&io;out.msg_iovlen=1;
                out.msg_control=sendctl;out.msg_controllen=sizeof(sendctl);
                c=CMSG_FIRSTHDR(&out);c->cmsg_level=IPPROTO_IPV6;c->cmsg_type=IPV6_PKTINFO;c->cmsg_len=CMSG_LEN(sizeof(*p));
                p=(void*)CMSG_DATA(c);p->ipi6_ifindex=ports[j].idx;
                sendmsg(fd,&out,0);
            }
        }
    }
}
