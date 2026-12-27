/* SPDX-License-Identifier: GPL-2.0-or-later
 * Standard miIO hello reflection; no proprietary peer protocol or token collection.
 * Only explicit ingress source prefixes and actual egress link broadcasts.
 */
#define _GNU_SOURCE
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <net/if.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <poll.h>
#include <time.h>
#include <syslog.h>
#include <errno.h>
#include <ctype.h>
#define MAX 16
struct net { uint32_t n,m; };
struct rule { char in[IFNAMSIZ],out[IFNAMSIZ]; struct net src,dst; uint64_t epoch; unsigned count; };
static struct rule rules[MAX];static int nr;
static struct { uint32_t src; uint16_t port; unsigned idx; uint64_t ms; } seen[64];
static unsigned next_seen;
static uint64_t now_ms(void){struct timespec t;if(clock_gettime(CLOCK_MONOTONIC,&t))return 0;return (uint64_t)t.tv_sec*1000+t.tv_nsec/1000000;}
static int parse_net(char *s,struct net *n,int dst) {
    char *p=strchr(s,'/'),*e;long bits;struct in_addr a;
    if(!p)return 0;
    *p++=0;bits=strtol(p,&e,10);
    if(!*p||*e||bits<1||bits>(dst?30:32)||inet_pton(AF_INET,s,&a)!=1)return 0;
    n->m=0xffffffffU<<(32-bits);n->n=ntohl(a.s_addr);
    return !(n->n&~n->m)&&n->n&&(n->n>>24)<224&&(n->n>>24)!=127;
}
static int name(const char *s) {
    size_t i,n=strlen(s);int zt=!strncmp(s,"zt",2);
    if(n<3||n>=IFNAMSIZ||(!zt&&strncmp(s,"br",2)))return 0;
    for(i=2;i<n;i++)if(zt?!isalnum((unsigned char)s[i]):!isdigit((unsigned char)s[i]))return 0;
    return 1;
}
static int load(const char *path) {
    FILE *f=fopen(path,"r");char l[256];int i;
    if(!f)return 0;
    while(fgets(l,sizeof(l),f)) {
        char a[16],b[40],c[16],d[40],x[2],*p=l;struct rule *r;uint32_t m;
        while(isspace((unsigned char)*p))p++;
        if(!*p||*p=='#')continue;
        if(nr>=MAX||sscanf(p,"%15s %39s %15s %39s %1s",a,b,c,d,x)!=4)goto bad;
        r=&rules[nr];
        if(!name(a)||!name(c)||((strncmp(a,"zt",2)==0)==(strncmp(c,"zt",2)==0))||!parse_net(b,&r->src,0)||!parse_net(d,&r->dst,1))goto bad;
        m=r->src.m<r->dst.m?r->src.m:r->dst.m;
        if((r->src.n&m)==(r->dst.n&m))goto bad;
        strcpy(r->in,a);strcpy(r->out,c);
        for(i=0;i<nr;i++)if(!strcmp(r->in,rules[i].in)&&!strcmp(r->out,rules[i].out)&&r->src.n==rules[i].src.n&&r->src.m==rules[i].src.m&&r->dst.n==rules[i].dst.n&&r->dst.m==rules[i].dst.m)goto bad;
        nr++;
    }
    fclose(f);return nr>0;
bad:fclose(f);return 0;
}
static int address(int fd,const char *ifn,uint32_t *ip,uint32_t *mask) {
    struct ifreq r;memset(&r,0,sizeof(r));strcpy(r.ifr_name,ifn);
    if(ioctl(fd,SIOCGIFADDR,&r))return 0;
    *ip=ntohl(((struct sockaddr_in*)&r.ifr_addr)->sin_addr.s_addr);
    if(ioctl(fd,SIOCGIFNETMASK,&r))return 0;
    *mask=ntohl(((struct sockaddr_in*)&r.ifr_netmask)->sin_addr.s_addr);return 1;
}
static int allowed(struct rule *r,int fd,uint32_t src,uint32_t dst) {
    uint32_t ip,m;
    src=ntohl(src);dst=ntohl(dst);
    if(!src||(src>>24)>=224||(src>>24)==127||(src&r->src.m)!=r->src.n)return 0;
    if(r->src.m!=0xffffffffU&&(src==r->src.n||src==(r->src.n|~r->src.m)))return 0;
    if(!address(fd,r->in,&ip,&m)||src==ip)return 0;
    if(!strncmp(r->in,"br",2)&&(src&m)!=(ip&m))return 0;
    /* Accept broadcast received on this interface; also accept a standard
     * targeted hello to the router's own ZT address, never LAN unicast. */
    if(dst!=0xffffffffU&&dst!=(ip|~m)&&!(strncmp(r->in,"zt",2)==0&&dst==ip))return 0;
    if(!address(fd,r->out,&ip,&m)||(ip&r->dst.m)!=r->dst.n)return 0;
    if(!strncmp(r->out,"br",2)&&m!=r->dst.m)return 0;
    if(!strncmp(r->out,"zt",2)&&m!=r->dst.m&&m!=0xffffffffU)return 0;
    return 1;
}
static int hello(const unsigned char *b,int n) {
    int i;if(n!=32||b[0]!=0x21||b[1]!=0x31||b[2]!=0||b[3]!=32)return 0;
    for(i=4;i<32;i++)if(b[i]!=0xff)return 0;
    return 1;
}
static int emit(struct rule *r,const unsigned char *b,uint32_t src,uint16_t port) {
    unsigned char p[60];uint16_t v;uint32_t dest=htonl(!strncmp(r->out,"zt",2)?0xffffffffU:(r->dst.n|~r->dst.m));
    struct sockaddr_in a;int one=1,fd=socket(AF_INET,SOCK_RAW,IPPROTO_RAW);
    if(fd<0)return 0;
    if(setsockopt(fd,IPPROTO_IP,IP_HDRINCL,&one,sizeof(one))||
       setsockopt(fd,SOL_SOCKET,SO_BROADCAST,&one,sizeof(one))||
       setsockopt(fd,SOL_SOCKET,SO_BINDTODEVICE,r->out,strlen(r->out)+1))goto done;
    memset(p,0,sizeof(p));p[0]=0x45;v=htons(sizeof(p));memcpy(p+2,&v,2);
    p[8]=4;p[9]=17;memcpy(p+12,&src,4);memcpy(p+16,&dest,4);
    memcpy(p+20,&port,2);v=htons(54321);memcpy(p+22,&v,2);
    v=htons(40);memcpy(p+24,&v,2);memcpy(p+28,b,32);
    memset(&a,0,sizeof(a));a.sin_family=AF_INET;a.sin_addr.s_addr=dest;
    if(sendto(fd,p,sizeof(p),0,(struct sockaddr*)&a,sizeof(a))==(ssize_t)sizeof(p)){close(fd);return 1;}
done:close(fd);return 0;
}
int main(int argc,char **argv) {
    int fd,one=1,i;struct sockaddr_in a;
    if(argc!=3||!load(argv[2]))return 2;
    if(!strcmp(argv[1],"check"))return 0;
    if(strcmp(argv[1],"run"))return 2;
    openlog("ynet-miot",LOG_PID,LOG_DAEMON);
    fd=socket(AF_INET,SOCK_DGRAM,0);if(fd<0)return 1;
    if(setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one))||setsockopt(fd,IPPROTO_IP,IP_PKTINFO,&one,sizeof(one)))return 1;
    memset(&a,0,sizeof(a));a.sin_family=AF_INET;a.sin_port=htons(54321);
    if(bind(fd,(struct sockaddr*)&a,sizeof(a)))return 1;
    for(;;){
        unsigned char b[64],ctl[128];struct sockaddr_in src;struct iovec io;struct msghdr msg;struct cmsghdr *c;
        unsigned idx=0;uint32_t dst=0;ssize_t n;uint64_t now;int k,matched=0;
        memset(&msg,0,sizeof(msg));io.iov_base=b;io.iov_len=sizeof(b);msg.msg_iov=&io;msg.msg_iovlen=1;
        msg.msg_name=&src;msg.msg_namelen=sizeof(src);msg.msg_control=ctl;msg.msg_controllen=sizeof(ctl);
        n=recvmsg(fd,&msg,0);if(n!=32||(msg.msg_flags&(MSG_TRUNC|MSG_CTRUNC))||!src.sin_port||!hello(b,n))continue;
        for(c=CMSG_FIRSTHDR(&msg);c;c=CMSG_NXTHDR(&msg,c))if(c->cmsg_level==IPPROTO_IP&&c->cmsg_type==IP_PKTINFO){
            struct in_pktinfo *pi=(void*)CMSG_DATA(c);idx=pi->ipi_ifindex;dst=pi->ipi_addr.s_addr;
        }
        if(!idx)continue;
        now=now_ms();if(!now)continue;
        for(k=0;k<64;k++)if(seen[k].ms&&seen[k].src==src.sin_addr.s_addr&&seen[k].port==src.sin_port&&seen[k].idx!=idx&&now-seen[k].ms<=1000)break;
        if(k<64)continue;
        for(i=0;i<nr;i++){
            struct rule *r=&rules[i];if(idx!=if_nametoindex(r->in)||!allowed(r,fd,src.sin_addr.s_addr,dst))continue;
            if(now/1000!=r->epoch){r->epoch=now/1000;r->count=0;}
            if(r->count++<4){
                static uint64_t last_error;
                matched=1;
                if(!emit(r,b,src.sin_addr.s_addr,src.sin_port)&&(!last_error||now-last_error>=30000)){
                    syslog(LOG_WARNING,"hello send failed on %s",r->out);last_error=now;
                }
            }
        }
        if(matched){seen[next_seen].src=src.sin_addr.s_addr;seen[next_seen].port=src.sin_port;seen[next_seen].idx=idx;seen[next_seen].ms=now;next_seen=(next_seen+1)%64;}
    }
}
