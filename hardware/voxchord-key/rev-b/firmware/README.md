# VoxChord Key B · Zephyr 4.1.0

[板定义](boards/others/voxkey/voxkey.dts) 使用 nRF52840 QIAA、内部校准 LFRC、500 ppm、HFXO 驱动 PDM。VCC 和 VDDH 同供电。按键在 P1.09，休眠前配置 SENSE_LOW。指示灯 P0.29 / .31 / .30，电量 P0.02 / AIN0。P0.13 输出 CLK，P0.24 接 DATA，按 DS-042 的 SEL 高电平和 Zephyr 4.1 nrfx 单声道 LEFT 下降沿采样，1.28 MHz ÷ 80 → 16 kHz。停钟休眠，麦克风常供电。USB 走专用 VBUS / D− / D+ 引脚。

BLE 与加密部分直接编译 [link.c](../../firmware/src/link.c)、[radio.c](../../firmware/src/radio.c)，协议常量从 shared/iMicLink.swift 提取。沿用 [Rev A 操作和配置脚本](../../firmware/README.md)。未改动 Mac、iOS 或协议。

## 烧录

1. 校验 [SHA256SUMS](artifacts/SHA256SUMS)。仅用于全新、空白 nRF52840 的一次性 SWD 整包为 [factory.hex](artifacts/factory.hex)，含 MBR/S140 7.3.0、定制 Adafruit 0.9.2、UICR 引导地址、应用与 SDK11 校验记录。先限流从 J1 模拟电池供电，USB 断开，检查 3V3。J-Link 以 TP4 作 VTref，TP3 地、TP2 时钟、TP1 数据，建议 1 MHz，写入后读回校验。不要让探针向已供电目标反灌电。已配对设备勿整片擦除。
2. 分步装机可先只烧 [loader-s140.hex](artifacts/loader-s140.hex)，再接电池和 USB 数据线，将 [application.uf2](artifacts/application.uf2) 复制到 VOXKEYBOOT。裸 [application.hex](artifacts/application.hex) 供调试及合并，单独写入不更新 boot settings。应用地址 0x27000，NVS 为 0xEC000–0xF3FFF，loader 起于 0xF4000，settings 位于 0xFF000。切勿混刷 XIAO 固件。
3. 未配对时插线并按键唤醒，已配对时连线双击 PTT，在紫灯 90 秒窗口运行 `python3 ../../firmware/provision.py /dev/cu.usbmodem…`，键入 Mac 当前六位码。需 pyserial。绿灯后按住录音，松手提交。
4. 后续 USB 更新也先进入紫灯窗口，按住 PTT，再从串口发送一行 `UF2`。按键复核 50 ms 后经 GPREGRET 0x57 进入引导盘，松开按键，复制应用 UF2。也可在复位时拉低 TP6（P1.11），TP5 是复位测试点。P1.10 为引导器保留的第二输入，未引到按钮。普通 PTT 唤醒不会触发 DFU。升级前核对镜像来源和摘要，原型引导不提供签名验证。

```sh
# 在已确认的紫灯窗口，保持实体按键按下。替换端口名
python3 -c 'import serial,sys; s=serial.Serial(sys.argv[1],115200,write_timeout=2); s.write(b"UF2\n"); s.flush()' /dev/cu.usbmodem…
```

## 构建与验证

在与 [Rev A](../../firmware/README.md) 相同的 west v4.1.0 工作环境安装 Arm GNU 14.2.Rel1、Ninja、intelhex，设置 ZEPHYR_BASE 和 GNUARMEMB_TOOLCHAIN_PATH，以下从本目录运行。引导构建会在独立源码树 src/boards/voxkey 内复制配置。版本 0.9.2 对应 commit eefbe6bda98b80cb296e2f1bb1c982d58fe4c12d。

```sh
export ZEPHYR_TOOLCHAIN_VARIANT=gnuarmemb
cmake -GNinja -S . -B /tmp/key-b-fw -DBOARD=voxkey
cmake --build /tmp/key-b-fw
cp /tmp/key-b-fw/zephyr/zephyr.hex artifacts/application.hex
cp /tmp/key-b-fw/zephyr/zephyr.uf2 artifacts/application.uf2
git clone --branch 0.9.2 --recursive https://github.com/adafruit/Adafruit_nRF52_Bootloader.git /tmp/key-b-loader
export PATH="$GNUARMEMB_TOOLCHAIN_PATH/bin:$PATH"
./boot.sh /tmp/key-b-loader
python3 package.py
(cd artifacts && shasum -a 256 -c SHA256SUMS)
```

实编应用 174,760 B Flash、250,368 B RAM，静态剩余 11,776 B。引导代码区 31,168 / 38,912 B。package.py 验证 683 块 UF2、族号 0xADA52840、全部 HEX 有效载荷、分区无交叠和合并后 CRC16 回读。编译告警包括 Zephyr 的测试 USB ID、RWX LOAD 段、旧引导上游固定 MBR 地址的 GCC array-bounds（仅降为告警）及 newlib 无操作系统调用桩。测试 ID 仅限样机，发布需申请 USB 标识并复核[引导组件许可](licenses/)。静态检查不能证明首次启动、SENSE、RAM 水位、BLE 吞吐或 USB 实物更新成功。
