# 载板、引脚与装配

采购 U1 为原厂已经装好射频、时钟、充电、USB 和麦克风的无排针 XIAO nRF52840 Sense。定制载板只加按键、电源口瞬态抑制、极性标记、调试窗和电池端接。嘉立创可加工双层裸板；JLC SMT 清单仅含 SW1、D1。U1 后装，电池和壳体最终装配。拆成这三道工序可避免对 MEMS 和预装 USB 连接器执行未经模组厂确认的二次整体回流。

## 电路与焊点

坐标以载板 KiCad 顶视为准，单位 mm。模组中心 (23.300, 12.200)，USB 口朝 +X，原厂 v1.1 U4 图形中心为 (148.5011, 105.0036)。从原厂图到本板统一平移，不镜像底面焊盘。

| 信号 | 物理位置 / 来源 | 连接与行为 |
|---|---|---|
| PTT | U1 排针位 1，D0 / P0.02，(30.92, 3.31) | 输入上拉，SW1 的 1/2 常通，3/4 接 GND。按下拉低；同脚低电平 SENSE 从 System OFF 唤醒 |
| VREF | U1 位 12，3V3，(25.84, 21.09) | 外引 TP1，仅给调试器作电压参考 |
| GND | U1 位 13，(28.38, 21.09) | J1-2、D1-1、SW1-3/4 |
| VBUS | U1 位 14，(30.92, 21.09) | D1-2，Nexperia 双向 TVS 跨 VBUS–GND；USB D+/D− 留在模组上，整机接触放电及数据线 ESD 需实测 |
| VBAT | U1 背面 BAT0，(23.6175, 7.755) | 接 J1-1；顶面 1.016 × 2.032 长圆焊盘，中心 Ø0.55 镀通孔供从反面补焊。背面 GND0 留空，使用排针位 13 接地 |
| USB-C | 原厂 USB1 | CC1、CC2 各有 5.1 kΩ Rd，壳体接地，USB FS 用于 UF2 / 配置。充电为 5 V 输入 |
| 充电 | 原厂 U2 BQ25101YFPT，R18 2.7 kΩ、R12 2.7 kΩ | P0.13 高阻选择约 50 mA；拉低变成约 100 mA。固件始终设为高阻。出货判据用电池厂家上限和台架实测充电峰值 |
| 电池测量 | VBAT → R16 1 MΩ → P0.31/AIN7 → R17 510 kΩ → P0.14 | P0.14 固定输出低，分压比 510/1510。SAADC 12 位，内部 0.6 V、增益 1/6、采样 40 µs。测量低于 3.4 V 且未插电则报错入睡 |
| LDO | 原厂 U6 SGM2040-3.3YUDH4G/TR | 3.3 V 电源来自模组既有电源路径，低电量时不能假定仍有稳压裕量 |
| PDM | MIC1 MSM261D3526H1CPM | pin 1 VDD=P1.10、2 CLK=P1.00、3 DATA=P0.16、4/6 GND、5 L/R=GND（左声道）。顶入声，与壳体声道方向一致 |
| RGB | 原厂 RGB6，公共阳极，串阻在模组 | R=P0.26、G=P0.30、B=P0.06，低有效。P0.17 为充电指示相关信号 |
| SWD | 透过载板 4.17 × 4.16 窗口接触模组背面 | TP5 SWDIO (31.8725,10.93)，TP3 SWDCLK (31.8725,13.47)，TP2 RESET (29.3325,10.93)，TP1 GND (29.3325,13.47)。与载板同名 TP1 分属两块板。装电池前探针测试，夹具以载板 VREF 为参考 |
| 射频 | 原厂 ANT1 与匹配网络，芯片天线中心约 (13.89,10.40) | 局部悬伸。载板两层禁铜窗口 x=12.7…18.7、y=2.85…21.25。电池最近边界 x=18.78；螺钉、金属标牌、线束不能移到天线下方 |

[Seeed 原厂 KiCad 原理图、布线工程与机械模型入口](https://wiki.seeedstudio.com/XIAO_BLE/) · [原厂 v1.1 设计压缩包](https://files.seeedstudio.com/wiki/XIAO-BLE/Seeed-Studio-XIAO-nRF52840V1.1-KiCad-Project-260105.zip) · [原厂 PDF 原理图](https://files.seeedstudio.com/wiki/XIAO-BLE/Seeed_Studio_XIAO_nRF52840_PDF.pdf) · [原厂机械 STEP](https://files.seeedstudio.com/wiki/XIAO-BLE/seeed-studio-xiao-nrf52840-3d-model.zip) · [TI BQ25101](https://www.ti.com/product/BQ25101) · [麦克风厂家规格书](https://cdn.robotshop.com/media/S/SED/RBC-Sed-44/pdf/seeed_studio_xiao_esp32s3_sense_2_4ghz_wi_fi_ble_5_microphone_datasheet.pdf)

资料锁定 SHA-256。Seeed v1.1 KiCad ZIP 为 `6315dde8901c11f69d1ab03ea4072fbed2a2ce1232b5634d57097701883853d5`，STEP ZIP 为 `0ee799787103e54f382a784abd425e841401934356d4e083308cb0f083bf63a8`。U1 的内部无源件随整模组购买。A 版载板封装省略未引出的 GPIO，以免在天线下引入焊盘。USB 右端需保留过伸。

## 装配与首板检查

1. 先组装 SW1 和 D1。SW1 按厂家顶视焊盘图定位；左右两焊盘中心距 4.15，上下 2.15，焊盘 1.05 × 0.65。核对静态开路、按下导通。J1、TP1 是板上焊盘，物料数量为 0。[Alps 图纸](https://tech.alpsalpine.com/cms.media/product_catalog_ta_02_skrp_en_2cd80f610b.pdf)
2. 定位无排针 U1，以两侧金属化半孔焊接 1、12、13、14；从载板背面 B+ 通孔与模组 BAT0 建立焊点。电池不在板上时目检、验证 J1 到模组 BAT0 的导通和极性，检查充电回路与 GND 无短路。通孔与底面锡包覆绝缘后，上方至电池保持余量。
3. 用限流电源模拟单节电池，检查 3V3、实际睡眠、按键唤醒、USB 枚举和低电阈值；再用电池模拟器或规定电池做 CC/CV、终止、再充电与密闭温升测试。核对 0–45 °C 电芯充电环境要求。原厂 BQ25101 的 TS 端固定电阻，整机无法据此感知软包温度；量产若要求电池温度自动切断，需改用与电芯 NTC 联动的电源板。
4. 板框用工厂铣边，调试窗内角保留自然铣刀圆角；不要做 V 割。批量拼板时由工厂指定工艺边、邮票孔及 fiducial，不在单板有效区削弱天线和定位孔边。模组和两个手工短引线焊点需独立装配/检验工时。
