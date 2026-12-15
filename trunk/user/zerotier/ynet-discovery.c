/* SPDX-License-Identifier: GPL-2.0-or-later
 * Explicit paired-site discovery requests over a trusted ZeroTier network.
 * No generic UDP forwarding, no reply proxy, no remote executable content.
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
#include <ctype.h>
#include <syslog.h>
#include <openssl/hmac.h>
#include <openssl/crypto.h>
#include <openssl/rand.h>
#define MAX 8
#define PORT 45431
#define PAYLOAD 1200
#define HDR 28
#define MAC 32
#define REPLAY 1024
#define WINDOW 60
struct subnet { uint32_t net,mask; };
struct pair { char lan[IFNAMSIZ],zt[IFNAMSIZ]; struct subnet local,remote; uint32_t peer; int modes,joined; unsigned idx; time_t epoch; unsigned count; unsigned char key[32]; struct { unsigned char nonce[12]; uint32_t ts; } seen[REPLAY]; unsigned next; };
static struct pair pairs[MAX];static int count;
static int subnet(char *s,struct subnet *n) {
    char *p=strchr(s,'/'),*e;long bits;struct in_addr a;
    if(!p)return 0;*p++=0;bits=strtol(p,&e,10);
    if(!*p||*e||bits<8||bits>30||inet_pton(AF_INET,s,&a)!=1)return 0;
    n->mask=0xffffffffU<<(32-bits);n->net=ntohl(a.s_addr);
    return !(n->net&~n->mask) && n->net && (n->net>>24)<224 && (n->net>>24)!=127;
}
static int host(uint32_t addr,struct subnet n) {
    uint32_t h=ntohl(addr);return (h&n.mask)==n.net&&h!=n.net&&h!=(n.net|~n.mask);
}
static int ifname(const char *s,int zt) {
    size_t i,n=strlen(s);if(n<3||n>=IFNAMSIZ)return 0;
    if(strncmp(s,zt?"zt":"br",2))return 0;
    for(i=2;i<n;i++)if(zt?!isalnum((unsigned char)s[i]):!isdigit((unsigned char)s[i]))return 0;
    return 1;
}
static int hexval(int c) {
    if(c>='0'&&c<='9')return c-'0';
    if(c>='a'&&c<='f')return c-'a'+10;
    if(c>='A'&&c<='F')return c-'A'+10;
    return -1;
}
static int keyparse(const char *s,unsigned char key[32]) {
    unsigned i;int a,b,nonzero=0;
    if(strlen(s)!=64)return 0;
    for(i=0;i<32;i++){a=hexval(s[i*2]);b=hexval(s[i*2+1]);if(a<0||b<0)return 0;key[i]=(a<<4)|b;nonzero|=key[i];}
    return nonzero!=0;
}
static int sign_packet(struct pair *p,unsigned char *buf,int len) {
    unsigned int maclen=0;
    return HMAC(EVP_sha256(),p->key,32,buf,len,buf+len,&maclen)!=NULL&&maclen==MAC;
}
static int verify_packet(struct pair *p,const unsigned char *buf,int len) {
    unsigned char digest[MAC];unsigned int maclen=0;uint32_t ts,now;unsigned i;
    if(len<HDR+MAC)return 0;
    memcpy(&ts,buf+12,4);ts=ntohl(ts);
    now=(uint32_t)time(NULL);
    if(now<1700000000U || ts<now-WINDOW || ts>now+WINDOW)return 0;
    if(!HMAC(EVP_sha256(),p->key,32,buf,len-MAC,digest,&maclen)||maclen!=MAC||
       CRYPTO_memcmp(digest,buf+len-MAC,MAC))return 0;
    for(i=0;i<REPLAY;i++)if(p->seen[i].ts==ts&&!memcmp(p->seen[i].nonce,buf+16,12))return 0;
    /* Never evict a nonce while its signed timestamp is still acceptable. */
    for(i=0;i<REPLAY;i++){
        unsigned k=(p->next+i)%REPLAY;
        if(!p->seen[k].ts||p->seen[k].ts<now-WINDOW){
            memcpy(p->seen[k].nonce,buf+16,12);p->seen[k].ts=ts;p->next=(k+1)%REPLAY;return 1;
        }
    }
    return 0;
}
static int load(const char *path) {
    FILE *f=fopen(path,"r");char line[384];int n;
    if(!f)return 0;
    while(fgets(line,sizeof(line),f)){
        char a[16],b[40],c[16],d[40],e[40],m[16],key[65],extra[2],*p=line;struct pair *q;struct in_addr peer;uint32_t mask;
        while(isspace((unsigned char)*p))p++;
        if(!*p||*p=='#')continue;
        if(count>=MAX||sscanf(p,"%15s %39s %15s %39s %39s %15s %64s %1s",a,b,c,d,e,m,key,extra)!=7)goto bad;
        q=&pairs[count];
        if(!keyparse(key,q->key))goto bad;
        if(!ifname(a,0)||!ifname(c,1)||!subnet(b,&q->local)||!subnet(e,&q->remote)||inet_pton(AF_INET,d,&peer)!=1)goto bad;
        if(!peer.s_addr||(ntohl(peer.s_addr)>>24)>=224||(ntohl(peer.s_addr)>>24)==127)goto bad;
        mask=q->local.mask<q->remote.mask?q->local.mask:q->remote.mask;
        if((q->local.net&mask)==(q->remote.net&mask))goto bad;
        if(!strcmp(m,"miot"))q->modes=1;else if(!strcmp(m,"ssdp"))q->modes=2;else if(!strcmp(m,"both"))q->modes=3;else goto bad;
        strcpy(q->lan,a);strcpy(q->zt,c);q->peer=peer.s_addr;
        for(n=0;n<count;n++)if(!strcmp(q->lan,pairs[n].lan)&&q->peer==pairs[n].peer&&!strcmp(q->zt,pairs[n].zt))goto bad;
        count++;
    }
    fclose(f);return 1;
bad:
    fclose(f);return 0;
}
static int local_ok(int fd,struct pair *p) {
    struct ifreq r;uint32_t a,m;
    memset(&r,0,sizeof(r));strcpy(r.ifr_name,p->lan);
    if(ioctl(fd,SIOCGIFADDR,&r))return 0;
    a=((struct sockaddr_in*)&r.ifr_addr)->sin_addr.s_addr;
    if(!host(a,p->local))return 0;
    if(ioctl(fd,SIOCGIFNETMASK,&r))return 0;
    m=((struct sockaddr_in*)&r.ifr_netmask)->sin_addr.s_addr;
    return ntohl(m)==p->local.mask;
}
static int query(int mode,const unsigned char *b,int n) {
    int i;
    if(mode==1) {
        if(n!=32||b[0]!=0x21||b[1]!=0x31||b[2]!=0||b[3]!=32)return 0;
        for(i=4;i<32;i++)if(b[i]!=0xff)return 0;
        return 1;
    }
    if(mode==2)return n>=19&&n<=PAYLOAD&&!memcmp(b,"M-SEARCH * HTTP/1.1",19);
    return 0;
}
static int rate(struct pair *p) {
    time_t now=time(NULL);if(now!=p->epoch){p->epoch=now;p->count=0;}
    return p->count++<8;
}
static int listener(int port) {
    int fd=socket(AF_INET,SOCK_DGRAM,0),one=1;struct sockaddr_in a;
    if(fd<0)return -1;
    if(setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one))||setsockopt(fd,IPPROTO_IP,IP_PKTINFO,&one,sizeof(one)))goto bad;
    memset(&a,0,sizeof(a));a.sin_family=AF_INET;a.sin_port=htons(port);
    if(bind(fd,(struct sockaddr*)&a,sizeof(a)))goto bad;
    return fd;
bad:close(fd);return -1;
}
static void join_ssdp(int fd,struct pair *p) {
    struct ip_mreqn m;unsigned idx=if_nametoindex(p->lan);
    memset(&m,0,sizeof(m));inet_pton(AF_INET,"239.255.255.250",&m.imr_multiaddr);
    if(p->joined&&p->idx!=idx){m.imr_ifindex=p->idx;setsockopt(fd,IPPROTO_IP,IP_DROP_MEMBERSHIP,&m,sizeof(m));p->joined=0;}
    p->idx=idx;
    if(idx&&!p->joined&&(p->modes&2)){m.imr_ifindex=idx;if(!setsockopt(fd,IPPROTO_IP,IP_ADD_MEMBERSHIP,&m,sizeof(m)))p->joined=1;}
}
static int emit_peer(int fd,struct pair *p,const unsigned char *b,int n,uint32_t source,uint16_t sport,int mode) {
    unsigned char buf[HDR+PAYLOAD+MAC],ctl[CMSG_SPACE(sizeof(struct in_pktinfo))];
    struct sockaddr_in dst;struct msghdr msg;struct iovec io;struct cmsghdr *c;struct in_pktinfo *pi;
    unsigned idx=if_nametoindex(p->zt);uint32_t ts=(uint32_t)time(NULL);if(!idx||ts<1700000000U)return -1;
    memcpy(buf,"YN02",4);buf[4]=mode;buf[5]=0;memcpy(buf+6,&source,4);memcpy(buf+10,&sport,2);
    ts=htonl(ts);memcpy(buf+12,&ts,4);if(RAND_bytes(buf+16,12)!=1)return -1;
    memcpy(buf+HDR,b,n);if(!sign_packet(p,buf,HDR+n))return -1;
    memset(&dst,0,sizeof(dst));dst.sin_family=AF_INET;dst.sin_addr.s_addr=p->peer;dst.sin_port=htons(PORT);
    memset(&msg,0,sizeof(msg));memset(ctl,0,sizeof(ctl));io.iov_base=buf;io.iov_len=HDR+n+MAC;
    msg.msg_name=&dst;msg.msg_namelen=sizeof(dst);msg.msg_iov=&io;msg.msg_iovlen=1;msg.msg_control=ctl;msg.msg_controllen=sizeof(ctl);
    c=CMSG_FIRSTHDR(&msg);c->cmsg_level=IPPROTO_IP;c->cmsg_type=IP_PKTINFO;c->cmsg_len=CMSG_LEN(sizeof(*pi));
    pi=(void*)CMSG_DATA(c);pi->ipi_ifindex=idx;
    return sendmsg(fd,&msg,0)<0?-1:0;
}
static void emit_lan(struct pair *p,const unsigned char *b,int n,uint32_t source,uint16_t sport,int mode) {
    /* Preserve the real controller IPv4 address/UDP port. Only validated
     * discovery requests are emitted; replies use normal routed unicast. */
    unsigned char packet[28+PAYLOAD];uint16_t v;uint32_t dest;
    int fd=socket(AF_INET,SOCK_RAW,IPPROTO_RAW),one=1;struct sockaddr_in dst;
    if(fd<0)return;
    if(setsockopt(fd,IPPROTO_IP,IP_HDRINCL,&one,sizeof(one))||
       setsockopt(fd,SOL_SOCKET,SO_BROADCAST,&one,sizeof(one))||
       setsockopt(fd,SOL_SOCKET,SO_BINDTODEVICE,p->lan,strlen(p->lan)+1))goto out;
    dest=htonl(p->local.net|~p->local.mask);
    if(mode==2)inet_pton(AF_INET,"239.255.255.250",&dest);
    memset(packet,0,28);packet[0]=0x45;v=htons(28+n);memcpy(packet+2,&v,2);
    packet[8]=4;packet[9]=17;memcpy(packet+12,&source,4);memcpy(packet+16,&dest,4);
    memcpy(packet+20,&sport,2);v=htons(mode==1?54321:1900);memcpy(packet+22,&v,2);
    v=htons(8+n);memcpy(packet+24,&v,2);memcpy(packet+28,b,n);
    memset(&dst,0,sizeof(dst));dst.sin_family=AF_INET;dst.sin_addr.s_addr=dest;
    if(sendto(fd,packet,28+n,0,(struct sockaddr*)&dst,sizeof(dst))<0)syslog(LOG_WARNING,"discovery injection failed");
out:close(fd);
}
int main(int argc,char **argv) {
    int f[3],i,j;struct pollfd pfd[3];unsigned char b[HDR+PAYLOAD+MAC],ctl[128];
    uint32_t ssdp;inet_pton(AF_INET,"239.255.255.250",&ssdp);
    if(argc!=3||!load(argv[2]))return 2;
    if(!strcmp(argv[1],"check"))return 0;
    if(strcmp(argv[1],"run")||!count)return 2;
    openlog("ynet-discovery",LOG_PID,LOG_DAEMON);
    f[0]=listener(54321);f[1]=listener(1900);f[2]=listener(PORT);
    for(i=0;i<3;i++){if(f[i]<0){syslog(LOG_ERR,"discovery listener failed");return 1;}pfd[i].fd=f[i];pfd[i].events=POLLIN;}
    for(;;){
        for(i=0;i<count;i++)join_ssdp(f[1],&pairs[i]);
        if(poll(pfd,3,2000)<=0)continue;
        for(j=0;j<3;j++){
            struct sockaddr_in src;struct msghdr msg;struct iovec io;struct cmsghdr *c;unsigned idx=0;uint32_t dst=0;int len,mode=j+1;
            if(!(pfd[j].revents&POLLIN))continue;
            memset(&msg,0,sizeof(msg));io.iov_base=b;io.iov_len=sizeof(b);msg.msg_iov=&io;msg.msg_iovlen=1;
            msg.msg_name=&src;msg.msg_namelen=sizeof(src);msg.msg_control=ctl;msg.msg_controllen=sizeof(ctl);
            len=recvmsg(f[j],&msg,0);
            if(len<=0||(msg.msg_flags&(MSG_TRUNC|MSG_CTRUNC)))continue;
            for(c=CMSG_FIRSTHDR(&msg);c;c=CMSG_NXTHDR(&msg,c))if(c->cmsg_level==IPPROTO_IP&&c->cmsg_type==IP_PKTINFO){
                struct in_pktinfo *pi=(void*)CMSG_DATA(c);idx=pi->ipi_ifindex;dst=pi->ipi_addr.s_addr;
            }
            if(!idx)continue;
            if(j<2){
                if(!query(mode,b,len)||!src.sin_port)continue;
                for(i=0;i<count;i++){
                    struct pair *q=&pairs[i];
                    if(!(q->modes&mode)||idx!=if_nametoindex(q->lan)||!local_ok(f[j],q)||!host(src.sin_addr.s_addr,q->local))continue;
                    if(mode==1&&dst!=0xffffffffU&&dst!=htonl(q->local.net|~q->local.mask))continue;
                    if(mode==2&&dst!=ssdp)continue;
                    if(rate(q))emit_peer(f[2],q,b,len,src.sin_addr.s_addr,src.sin_port,mode);
                }
            } else {
                uint32_t source;uint16_t sport;
                if(len<=HDR+MAC||len>HDR+PAYLOAD+MAC||memcmp(b,"YN02",4)||b[5]||src.sin_port!=htons(PORT))continue;
                mode=b[4];memcpy(&source,b+6,4);memcpy(&sport,b+10,2);
                if(!sport||!query(mode,b+HDR,len-HDR-MAC))continue;
                for(i=0;i<count;i++){
                    struct pair *q=&pairs[i];
                    if(!(q->modes&mode)||idx!=if_nametoindex(q->zt)||src.sin_addr.s_addr!=q->peer||
                       !host(source,q->remote)||!local_ok(f[0],q))continue;
                    if(rate(q)&&verify_packet(q,b,len))emit_lan(q,b+HDR,len-HDR-MAC,source,sport,mode);
                }
            }
        }
    }
}
