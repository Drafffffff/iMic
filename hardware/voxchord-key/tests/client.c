#include "key.h"
#include "host.h"
#include <unistd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <signal.h>
static int fd;
static const char *store;
static int cli_host_slot = 1;
static int cli_paired_mask = 1;

static void fixture_telemetry(struct key_telemetry *out) {
    out->battery_mv = 4060;
    out->battery_pct = 88;
    out->usb_powered = true;
    out->charging_state = "charging_est";
    out->host_slot = cli_host_slot;
    out->paired_slots = cli_paired_mask;
}

int settings_save_one(const char *key,const void *p,size_t n) {
    FILE *f=fopen(store,"wb"); assert(f);
    int err=fwrite(p,1,n,f)!=n;
    return fclose(f) || err;
}
int radio_read(uint8_t *p,size_t n) {
    ssize_t cnt=recv(fd,p,n<23?n:23,MSG_DONTWAIT);
    if (cnt<0 && errno==EAGAIN) return 0;
    return cnt<=0 ? -EPIPE : (int)cnt;
}
int radio_write(const uint8_t *p,size_t n,bool ack) {
    while(n) {
        ssize_t sent=send(fd,p,n>20?20:n,0);
        if (sent<=0) return -EPIPE;
        p+=sent;n-=sent;
    }
    return 0;
}
static void check(int err,const char *label) {
    if (err) {fprintf(stderr,"%s failed (%d)\n",label,err); exit(1);}
}
int main(int argc,char **argv) {
    assert(argc==5 || argc==6 || argc==7);
    alarm(argc==6 ? 120 : 12);
    if (argc==7) {
        cli_host_slot = atoi(argv[5]);
        cli_paired_mask = atoi(argv[6]);
    }
    link_set_telemetry_cb(fixture_telemetry);
    struct sockaddr_in address={.sin_family=AF_INET,.sin_port=htons(atoi(argv[1])),
                               .sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    fd=socket(AF_INET,SOCK_STREAM,0);
    check(connect(fd,(void *)&address,sizeof(address)),"connect");
    struct peer_record peer={0};
    store=argv[4];
    bool pair=strcmp(argv[3],"-")!=0;
    if(pair) snprintf(peer.mac,sizeof(peer.mac),"%s",argv[2]);
    else {FILE *f=fopen(store,"rb");assert(f && fread(&peer,sizeof(peer),1,f)==1);fclose(f);}
    check(link_start(&peer,argv[3],pair),"hello");
    while(!link_ready()) {check(link_poll(),"handshake");usleep(500);}
    check(link_begin(0xb1e0),"start");
    if(argc==6) {
        FILE *pcm=fopen(argv[5],"rb");assert(pcm);
        int16_t audio[320];size_t n;
        while((n=fread(audio,sizeof(*audio),320,pcm))) {
            memset(audio+n,0,(320-n)*sizeof(*audio));
            check(link_audio(audio),"speech");check(link_poll(),"stream");usleep(20000);
        }
        assert(!ferror(pcm));fclose(pcm);
    } else {
        for(int frame=0;frame<25;frame++) {
            int16_t audio[320];
            for(int i=0;i<320;i++)audio[i]=(int16_t)(frame*320+i-4000);
            check(link_audio(audio),"PCM");
        }
    }
    check(link_end(false),"end");
    while(!link_finished()) {check(link_poll(),"result");usleep(500);}
    if(argc==5 || argc==7) {
        link_reset_session();
        check(link_send_return(42),"return");
        bool applied=false;
        while(!link_input_done(&applied)) {check(link_poll(),"input.result");usleep(500);}
        if(!applied) {fprintf(stderr,"return rejected\n"); exit(1);}
    }
    link_clear();close(fd);
    return 0;
}
