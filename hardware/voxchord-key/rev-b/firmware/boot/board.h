#pragma once
#define LEDS_NUMBER 2
#define LED_PRIMARY_PIN 29
#define LED_SECONDARY_PIN 31
#define LED_STATE_ON 0
#define BUTTONS_NUMBER 2
/* PTT must never force DFU on a normal System OFF wake. */
#define BUTTON_1 (32 + 11)
#define BUTTON_2 (32 + 10)
#define BUTTON_PULL NRF_GPIO_PIN_PULLUP
#define ENABLE_DCDC_0 0
#define ENABLE_DCDC_1 0
#define BLEDIS_MANUFACTURER "VoxChord"
#define BLEDIS_MODEL "Key B"
#define USB_DESC_VID 0xCAFEu
#define USB_DESC_UF2_PID 0x4011
#define USB_DESC_CDC_ONLY_PID 0x4012
#define UF2_PRODUCT_NAME "VoxChord Key B"
#define UF2_VOLUME_LABEL "VOXKEYBOOT"
#define UF2_BOARD_ID "nRF52840-VoxChord-B"
#define UF2_INDEX_URL "https://github.com/adafruit/Adafruit_nRF52_Bootloader"
