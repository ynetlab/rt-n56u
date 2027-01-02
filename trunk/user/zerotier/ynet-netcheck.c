/* SPDX-License-Identifier: GPL-2.0-or-later */
#define _GNU_SOURCE
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
static int parse_prefix(const char *s,struct in6_addr *a,int *bits,int routed) {
    char b[80],*p,*end;long n;unsigned i;
    if(strlen(s)>=sizeof(b))return 0;
    strcpy(b,s);p=strchr(b,'/');if(!p)return 0;*p++=0;
    n=strtol(p,&end,10);if(!*p||*end||n<0||n>128||inet_pton(AF_INET6,b,a)!=1)return 0;
    /* Route eligibility is stricter than firewall syntax. */
    if(routed) {
        if(!((a->s6_addr[0]&0xfe)==0xfc || (a->s6_addr[0]&0xe0)==0x20))return 0;
        if(n<((a->s6_addr[0]&0xfe)==0xfc?7:3))return 0;
    }
    for(i=n;i<128;i++)if(a->s6_addr[i/8]&(0x80>>(i%8)))return 0;
    *bits=n;return 1;
}
static int prefix(const char *s,struct in6_addr *a,int *bits) { return parse_prefix(s,a,bits,1); }
static int pair(const char *a,const char *b) {
    struct in6_addr x,y;int i,m,n;
    if(!prefix(a,&x,&m)||!prefix(b,&y,&n))return 1;
    if(m>n)m=n;
    for(i=0;i<m;i++)if((x.s6_addr[i/8]^y.s6_addr[i/8])&(0x80>>(i%8)))return 0;
    return 1;
}
static int tcp(const char *host,const char *port) {
    struct addrinfo hints,*list,*p;long n;char *end;int result=1;
    n=strtol(port,&end,10);if(!*port||*end||n<1||n>65535||strlen(host)>253)return 2;
    memset(&hints,0,sizeof(hints));hints.ai_socktype=SOCK_STREAM;hints.ai_family=AF_UNSPEC;hints.ai_flags=AI_NUMERICSERV;
    if(getaddrinfo(host,port,&hints,&list))return 1;
    for(p=list;p;p=p->ai_next) {
        int fd=socket(p->ai_family,SOCK_STREAM,0),err=0; socklen_t len=sizeof(err);struct pollfd f;
        if(fd<0)continue;
        if(fcntl(fd,F_SETFL,O_NONBLOCK)<0){close(fd);continue;}
        f.fd=fd;f.events=POLLOUT;
        if(connect(fd,p->ai_addr,p->ai_addrlen)==0 ||
           (errno==EINPROGRESS && poll(&f,1,2500)>0 && !getsockopt(fd,SOL_SOCKET,SO_ERROR,&err,&len)&&!err))result=0;
        close(fd);if(!result)break;
    }
    freeaddrinfo(list);return result;
}
int main(int argc,char **argv) {
    if(argc==3&&!strcmp(argv[1],"firewall6")) {struct in6_addr a;int bits;return parse_prefix(argv[2],&a,&bits,0)?0:1;}
    if(argc==3&&!strcmp(argv[1],"prefix6")) {struct in6_addr a;int bits;return prefix(argv[2],&a,&bits)?0:1;}
    if(argc==4&&!strcmp(argv[1],"pair6"))return pair(argv[2],argv[3]);
    if(argc==4&&!strcmp(argv[1],"tcp"))return tcp(argv[2],argv[3]);
    return 2;
}
