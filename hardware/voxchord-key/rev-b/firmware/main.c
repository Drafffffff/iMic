#include "key.h"
#include "pins.h"
#include <zephyr/kernel.h>
#include <zephyr/audio/dmic.h>
#include <zephyr/drivers/adc.h>
#include <zephyr/dt-bindings/adc/nrf-saadc.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/drivers/uart.h>
#include <zephyr/sys/reboot.h>
#include <zephyr/settings/settings.h>
#include <zephyr/usb/usb_device.h>
#include <zephyr/sys/poweroff.h>
#include <zephyr/random/random.h>
#include <hal/nrf_gpio.h>
#include <hal/nrf_power.h>
#include <ctype.h>
#include <string.h>

static const struct gpio_dt_spec key = GPIO_DT_SPEC_GET(DT_NODELABEL(ptt),gpios);
static const struct gpio_dt_spec red = GPIO_DT_SPEC_GET(DT_ALIAS(led0),gpios);
static const struct gpio_dt_spec green = GPIO_DT_SPEC_GET(DT_ALIAS(led1),gpios);
static const struct gpio_dt_spec blue = GPIO_DT_SPEC_GET(DT_ALIAS(led2),gpios);
static const struct device *const mic = DEVICE_DT_GET(DT_NODELABEL(pdm0));
static const struct device *const uart = DEVICE_DT_GET(DT_NODELABEL(board_cdc_acm_uart));
static struct peer_record record;
static char code[7];
static bool saved;
static int read_peer(const char *name, size_t len, settings_read_cb read_cb, void *arg)
{
    if (strcmp(name,"peer")) return -ENOENT;
    if (len != sizeof(record) || read_cb(arg,&record,len) != len || record.mac[36]) return -EIO;
    saved = true;
    return 0;
}
SETTINGS_STATIC_HANDLER_DEFINE(voice,"voice",NULL,read_peer,NULL,NULL);

static void led(bool r,bool g,bool b)
{
    gpio_pin_set_dt(&red,r);
    gpio_pin_set_dt(&green,g);
    gpio_pin_set_dt(&blue,b);
}
static bool pressed(void) { return gpio_pin_get_dt(&key) > 0; }
static bool valid_uuid(const char *s)
{
    for (int i=0;i<36;i++) {
        if (i==8 || i==13 || i==18 || i==23) { if (s[i]!='-') return false; }
        else if (!isxdigit((unsigned char)s[i])) return false;
    }
    return true;
}

/* Physical USB-only provisioning, volatile code. Host sends UUID SPACE 6 digits LF. */
static int provision(void)
{
    if (usb_enable(NULL)) return -EIO;
    char line[44] = {0};
    size_t used=0;
    int64_t end=k_uptime_get()+90000;
    while (k_uptime_get()<end) {
        unsigned char c;
        if (uart_poll_in(uart,&c)) { k_msleep(5); continue; }
        if (c=='\r') continue;
        if (c=='\n') {
            /* A physical hold during the wired provisioning window is required. */
            if (used == 3 && !memcmp(line, "UF2", 3) && pressed()) {
                k_msleep(50);
                if (!pressed()) return -EACCES;
                NRF_POWER->GPREGRET = 0x57;
                sys_reboot(SYS_REBOOT_COLD);
            }
            if (used!=43 || line[36]!=' ' || !valid_uuid(line)) return -EINVAL;
            for (int i=37;i<43;i++) if (!isdigit((unsigned char)line[i])) return -EINVAL;
            memcpy(record.mac,line,36); record.mac[36]=0;
            memcpy(code,line+37,6);
            memset(line,0,sizeof(line));
            return 0;
        }
        if (used==sizeof(line)-1) return -EMSGSIZE;
        line[used++]=c;
    }
    return -ETIMEDOUT;
}

static int battery_mv(void)
{
    static const struct adc_dt_spec sense = ADC_DT_SPEC_GET(DT_NODELABEL(battery));
    int16_t raw;
    struct adc_sequence seq = { .buffer = &raw, .buffer_size = sizeof(raw) };
    if (!adc_is_ready_dt(&sense) || adc_channel_setup_dt(&sense) ||
        adc_sequence_init_dt(&sense, &seq) || adc_read_dt(&sense, &seq)) return -EIO;
    int32_t mv = raw;
    if (adc_raw_to_millivolts_dt(&sense, &mv)) return -EIO;
    return (int)((int64_t)mv * DT_PROP(DT_NODELABEL(battery), full_ohms) /
                 DT_PROP(DT_NODELABEL(battery), output_ohms));
}

K_MEM_SLAB_DEFINE_STATIC(audio_pool,640,12,4);
static struct k_msgq pending;
static struct k_thread mic_thread;
K_THREAD_STACK_DEFINE(mic_stack,2048);
static atomic_t stop_requested, producer_done, producer_error;
static bool producer_started;
static int64_t capture_started;
static void produce(void *unused1,void *unused2,void *unused3)
{
    struct pcm_stream_cfg stream={.pcm_rate=16000,.pcm_width=16,.block_size=640,.mem_slab=&audio_pool};
    struct dmic_cfg cfg={
        .io={.min_pdm_clk_freq=1100000,.max_pdm_clk_freq=3250000,.min_pdm_clk_dc=40,.max_pdm_clk_dc=60},
        .streams=&stream,.channel={.req_num_streams=1,.req_num_chan=1,
        .req_chan_map_lo=dmic_build_channel_map(0,0,PDM_CHAN_LEFT)}};
    /* SEL high, latch falling. Supply stays on, clock stop selects sleep. */
    int err=dmic_configure(mic,&cfg);
    if (!err) err=dmic_trigger(mic,DMIC_TRIGGER_START);
    unsigned count=0,released=0;
    if (!err) led(true,true,false);
    while (!err && count<30000 && released<2 && !atomic_get(&stop_requested)) {
        void *block=NULL;
        uint32_t size=0;
        err=dmic_read(mic,0,&block,&size,150);
        if (err) break;
        err=size==640 ? k_msgq_put(&pending,block,K_NO_WAIT) : -EIO;
        k_mem_slab_free(&audio_pool,block);
        count++;
        released=pressed() ? 0 : released+1;
    }
    dmic_trigger(mic,DMIC_TRIGGER_STOP);
    led(err!=0,false,err==0);
    atomic_set(&producer_error,err);
    atomic_set(&producer_done,1);
}

static void start_capture(void)
{
    k_msgq_init(&pending,link_acquire_pcm_queue(),640,PENDING_BLOCKS);
    capture_started=k_uptime_get();
    producer_started=true;
    k_thread_create(&mic_thread,mic_stack,K_THREAD_STACK_SIZEOF(mic_stack),produce,NULL,NULL,NULL,
                    K_PRIO_PREEMPT(3),0,K_NO_WAIT);
}

static void stop_capture(void)
{
    if (!producer_started) return;
    atomic_set(&stop_requested,1);
    k_thread_join(&mic_thread,K_FOREVER);
    producer_started=false;
    link_release_pcm_queue();
}

static int upload(void)
{
    uint16_t id;
    int err=atomic_get(&producer_error);
    if (!err) err=sys_csrand_get(&id,sizeof(id));
    /* Paired with LinkServer.canCaptureInputTarget for pre-authentication PCM. */
    if (!err && k_uptime_get()-capture_started>=4000) err=-ETIMEDOUT;
    if (!err) err=link_begin(id);
    unsigned sent=0;
    int16_t pcm[320];
    while (!err) {
        if ((err=atomic_get(&producer_error)) || (err=link_poll())) break;
        if (!k_msgq_get(&pending,pcm,K_MSEC(5))) {
            err=link_audio(pcm);
            sent++;
        } else if (atomic_get(&producer_done) && !k_msgq_num_used_get(&pending)) break;
    }
    stop_capture();
    if (!err) err=atomic_get(&producer_error);
    return err ? err : link_end(sent<25);
}

static int run(void)
{
    if (settings_subsys_init() || settings_load_subtree("voice")) return -EIO;
    bool cable=(NRF_POWER->USBREGSTATUS & POWER_USBREGSTATUS_VBUSDETECT_Msk)!=0;
    bool pairing=!saved;
    if (saved) {
        if (!pressed()) return 0;
        if (battery_mv()<3400 && !cable) return -ERANGE;
        start_capture();
        if (cable) {
            /* Double-tap while cabled to re-enrol. The first press is captured
             * immediately so an ordinary hold also works during charging. */
            int64_t until=k_uptime_get()+250;
            while (pressed() && k_uptime_get()<until) k_msleep(5);
            if (!pressed()) {
                k_msleep(25);
                if (!pressed()) {
                    until=k_uptime_get()+350;
                    while (!pressed() && k_uptime_get()<until) k_msleep(5);
                    if (pressed()) { k_msleep(25); pairing=pressed(); }
                }
            }
            if (pairing) stop_capture();
        }
    }
    if (pairing) {
        if (!cable) return -EACCES;
        led(true,false,true);
        int err=provision();
        if (err) return err;
    }
    if (pairing) led(false,false,true);
    int err=radio_connect(record.mac);
    if (!err) err=link_start(&record,code,pairing);
    memset(code,0,sizeof(code));
    int64_t end=k_uptime_get()+12000;
    while (!err && !link_ready() && k_uptime_get()<end) { err=link_poll(); k_msleep(2); }
    if (err || !link_ready()) return err ? err : -ETIMEDOUT;
    if (pairing) { led(false,true,false); k_msleep(800); return 0; }
    err=upload();
    end=k_uptime_get()+180000;
    while (!err && !link_finished() && k_uptime_get()<end) { err=link_poll(); k_msleep(5); }
    if (!err && !link_finished()) err=-ETIMEDOUT;
    return err;
}
int main(void)
{
    gpio_pin_configure_dt(&key,GPIO_INPUT);
    gpio_pin_configure_dt(&red,GPIO_OUTPUT_INACTIVE);
    gpio_pin_configure_dt(&green,GPIO_OUTPUT_INACTIVE);
    gpio_pin_configure_dt(&blue,GPIO_OUTPUT_INACTIVE);
    /* Allow the key to settle and the 1M/1M + 100 nF divider to charge
     * on first battery connection. System OFF retains the charged node. */
    bool wake = (NRF_POWER->RESETREAS & POWER_RESETREAS_OFF_Msk) != 0;
    NRF_POWER->RESETREAS = NRF_POWER->RESETREAS;
    k_msleep(wake ? 25 : 300);
    int err=run();
    stop_capture();
    radio_close();
    link_clear();
    memset(&record,0,sizeof(record));
    led(err!=0,err==0,false);
    k_msleep(450);
    led(false,false,false);
    while (pressed()) k_msleep(20);
    /* The capsule stays powered in System OFF. Hold its clock inactive. */
    nrf_gpio_pin_clear(VK_PDM_CLK);
    nrf_gpio_cfg_output(VK_PDM_CLK);
    BUILD_ASSERT(DT_SAME_NODE(DT_GPIO_CTLR(DT_NODELABEL(ptt), gpios), DT_NODELABEL(gpio1)));
    nrf_gpio_cfg_sense_input(NRF_GPIO_PIN_MAP(1, DT_GPIO_PIN(DT_NODELABEL(ptt), gpios)),
                             NRF_GPIO_PIN_PULLUP,NRF_GPIO_PIN_SENSE_LOW);
    sys_poweroff();
    return 0;
}
