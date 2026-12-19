# Rev B · 原理与制造约束

[KiCad 工程](Key-B.kicad_pro) · [原理图](fabrication/schematic.pdf) · [裸板顶视](fabrication/Key-B.png) · [工艺框](fabrication/Panel.png) · [来源和料库快照](stock.csv)

## 先确认接单条件

[嘉立创公开的 C356849](https://jlcpcb.com/partdetail/E73-2G4M08S1C/C356849) 明列 **Standard Only / X-ray Required**。国内 [立创商城](https://item.szlcsc.com/332782.html) 的 SMT 扩展库有库存，[国内 SMT 目录](https://www.jlc-smt.com/lcsc/detail/C356849.html)也明确标注标准型专用，见[官方实检与试算](JLC-DFM.md)。[国内工艺说明](https://www.jlc-smt.com/help_document/id/30669.html) 的经济型 255±5 °C 与亿佰特无铅峰值 230–250 °C 不匹配。推荐按标准型单面 240±5 °C 审图，要求核温并检查模组底部焊点。另查 C5119772 有商城展示数量但未见可核的国内 SMT 库存，海外装配库存为零。C5118826 和 C20416747 查无现货，C2688382 需要外接天线。

| 交厂用途 | 文件 |
|---|---|
| 34 × 34 mm 单板，供 DFM 或由厂方代拼 | [单板 Gerber](fabrication/Key-B-Gerber.zip) |
| 74 × 74 mm 标准线单片工艺框，供工厂评审 | [工艺框 Gerber](fabrication/Panel-Gerber.zip) |
| 两种板共用，1 框 1 板，5 框 5 台 | [SMT BOM](fabrication/JLC-CN-BOM.csv) · [CPL](fabrication/JLC-CPL.csv) |
| 校核用 | [逐料单价与五台预算](BOM.csv) · [全引脚旋转拟合](fabrication/reports/orientation.csv) · [本地报告](fabrication/reports/) |

两份 ZIP 二选一。双层 FR4、0.8 mm、1 oz、绿色阻焊、沉金、过孔双面盖油，顶面 28 位。坐标均为成品板左上原点，X 右、Y 上，单位 mm，工艺框外角在 (−20,+20)。不要只对坐标做平移。若平台改为工艺框左下原点，整套坐标需同步加 (20,54)。框上 3 个 Ø1 铜 / Ø3 开窗全局 MARK，4 个 Ø3 工艺孔。左、右、下边共 4 组各 5 个 Ø0.50、节距 0.80 的分板孔，4 mm 铣槽。USB 有突出，勿改零间距 V 割。使用治具铣断连接桥，修到 34 mm 方形，勿掰板或冲击 MEMS。J2 四个固定脚请厂方按[插脚上锡说明](https://www.jlc-smt.com/help_document/id/22101.html)补钢网开口，Gerber 顶膏仅包含 123 个 SMD 焊盘。首板检查壳脚焊锡和插拔强度。禁止对麦克风超声清洗、吹气或让助焊剂堵孔。

## 器件与引脚

U1 按 [亿佰特手册 v2.4 第 5–9 页](https://www.ebyte.com/downpdf/444.html)、[尺寸图](https://www.ebyte.com/Uploadfiles/Picture/2020-3-27/20203271347476003.jpg) 及[产品页](https://www.ebyte.com/product/444.html)核对。模组含屏蔽罩、陶瓷天线、32 MHz 晶体，厂家列 CE、RoHS，整机另验。底视图镜像至顶视，1 脚在右下，沿右侧向上递增，内排焊盘也开膏。表中空闲脚均有独立 NC 标记。

| 号 | 功能及连接 | 号 | 功能及连接 | 号 | 功能及连接 |
|---|---|---|---|---|---|
|1|P1.11 → TP6 DFU|16|P0.08 NC|31|D+ → DP|
|2|P1.10 空闲，loader 上拉|17|P1.09 → PTT|32|P0.20 NC|
|3|P0.03 NC|18|AIN2 NC|33|P0.13 → PDM_CLK|
|4|AIN4 NC|19|VCC → 3V3|34|P0.22 NC|
|5|GND|20|P0.12 NC|35|P0.24 → PDM_DIN|
|6|P1.13 NC|21|GND|36|P1.00 NC|
|7|AIN0 / P0.02 → SENSE|22|P0.07 NC|37|SWDIO → TP1|
|8|AIN5 / P0.29 → RED|23|VDDH → 3V3|38|P1.02 NC|
|9|AIN7 / P0.31 → GREEN|24|GND|39|SWDCLK → TP2|
|10|AIN6 / P0.30 → BLUE|25|DCCH NC|40|P1.04 NC|
|11|XL1 NC|26|P0.18 / RESET → TP5|41|NFC1 NC|
|12|P0.26 NC|27|VBUS → USB 5 V|42|P1.06 NC|
|13|XL2 NC|28|P0.15 NC|43|NFC2 NC|
|14|P0.06 NC|29|D− → DM| | |
|15|AIN3 NC|30|P0.17 NC| | |

- [Nordic 正常电压模式](https://docs.nordicsemi.com/r/bundle/ps_nrf52840/page/power.html) 将 VDDH 和 VDD 短接，REG0 的 DCCH 不接，软件不启用 DCDC0。模组图中已接 DECUSB，载板另放 C1 4.7 µF 到 VBUS，C2/C3 100 nF + 4.7 µF 到 3V3。手册写明 32.768 kHz 晶体需外接，此板用 LFRC 校准。天线在 Y 正向边缘，X 13.1–28.9、Y 30.55–34 全铜层禁线、禁焊盘、禁孔、禁铺铜。窗口由天线图、最后一排焊盘和板边确定，厂家未给出该数字的性能保证。底层主地面连通。电池、线束和螺钉避开窗口，装壳后实测 RF。
- [MK1 DS-042 第 3、7、9、12 页](https://atta.szlcsc.com/upload/public/pdf/source/20250417/FFCE6EA3A1F270F7DA3F96571552317A.pdf) 的 1=VDD，2/5=地，3=DATA，4=CLK，6=SEL 接 VDD，时钟上升沿输出、下降沿采样。供电 1.6–3.6 V，标准模式 1.1–4 MHz。C8 100 nF，C9/C10/C11 合计标称 10.4 µF，注意直流偏压降容。短距离板内直连，预留首件验证时钟边沿、射频串扰及是否需另加串阻。顶入声口 Ø0.65，板坐标 (6.65,29.18)，无板下声孔。
- [J2 韩荣图](https://atta.szlcsc.com/upload/public/pdf/source/20220525/466408E853115E789EDB0DDC29077C05.pdf) 有 16 个触点，四对电源地共焊尾。A1/B12、A12/B1 及 4 壳脚接地，A4/B9、A9/B4 接 VBUS。A5、B5 各独立 5.1 kΩ 下拉，A8/B8 NC。A6/B6 为 DP、A7/B7 为 DM。连接 [ST USBLC6-2SC6](https://atta.szlcsc.com/upload/public/pdf/source/20140724/1457707160627.pdf) 的 3/4 和 1/6，2=地，5=VBUS。全速 USB 顶面短线无换层，未作阻抗认证。定位孔 Ø0.60。固定槽按 [C165948 立创库](https://easyeda.com/api/products/C165948/components?version=6.4.19)取 0.80 mm 宽，保留 HR 图的 1.4/1.7 mm 长度与中心。须复核实物和孔公差。USB 只连接 5 V 主机，无 PD 协商。
- [U2 TP4054 规格第 6–8 页](https://atta.szlcsc.com/upload/public/pdf/source/20140621/1457707095588.pdf) 的 1=CHRG 开漏悬空，2=地，3=BAT，4=VBUS 带 C5 1 µF，5=PROG。R3 + R4 = 20 kΩ，低电流公式 1000 / 20000 = 0.05 A，105 mAh 约 0.48C。标称 C/10 终止约 5 mA。电池端常挂系统负载，无独立电源路径、温度测量或反接保护，工作时会影响终止判定。先限流台架验证，电池须带保护并核实极性及允许条件。USB 无电池状态不作稳定供电保证。
- [U3 XC6206 SOT-23](https://atta.szlcsc.com/upload/public/pdf/source/20130823/1457706639850.pdf) 的 1=GND，2=3V3，3=VBAT，C4 输入 4.7 µF。电池接近低压时会进入压差区。R5/R6 各 1 MΩ、C6 100 nF，4.2 V 时约 2.1 µA，时间常数 50 ms，ADC 在冷启动等待 300 ms。软件 3.4 V 门限需实机标定。
- [SW1 第 2 页](https://atta.szlcsc.com/upload/public/pdf/source/20171113/C139797_15105612676371115729.pdf) 的 1/2 接 PTT，3/4 接地。内部上拉、C7 100 nF、唤醒等待及释放连续两帧去抖。[D2 第 8 页](https://atta.szlcsc.com/upload/public/pdf/source/20260409/3B295D1557E6935625A7B31775FA87F4.pdf) 的 1=红、2=共阳、3=绿、4=蓝，各阴极串 1 kΩ，低有效。蓝绿正向压降和亮度需低电量实测。

## 贴装方向与本地复验

顶视逆时针，从立创 EDA 同料号零位起算。U1、U3、D2、SW1、MK1 为 0°，U2 为 180°，D1、J2 为 270°。白点标 1 脚，USB 开口向左。用 rotations.py 对八个带方向或异形器件全焊盘去平移拟合，U1 增加内端余量后最大中心差 0.061 mm，D2 与 J2 采用厂家推荐尺寸，最大差分别 0.135 和 0.149 mm。KiCad POS 记录本体中心，发往国内站的 CPL 已单独校正 U1 与 J2 库原点。按[嘉立创 FAQ](https://jlcpcb.com/help/article/pcb-assembly-faqs-part-2)，平台机台库零度可能与设计库不同。两套官方贴装预览均已核验，机台吸取中心和最终钢网由厂方确认。

按[公开工艺表](https://www.jlc.com/portal/vtechnology.html)核对，项目约束为铜间距和线宽 ≥0.16、孔到铜 ≥0.20、孔间 ≥0.25、铜离边 ≥0.35 mm，过孔 Ø0.60/0.30，最近两贴片焊盘相隔 0.20 mm。PCB 检查含铺铜、孔、封装庭院和网表。audit.py 另核两层天线窗口、过孔至焊盘、123 个钢网开口中心、135 个原理图引脚、顶面 POS、钻槽、ZIP 和库存覆盖。[厂家 DFM 的剩余警告](JLC-DFM.md)、焊盘共面度、钢网补偿及焊接结果仍待首件确认。重新导出会更新 ZIP 时间戳，建议在副本中复现，保留已检测的原包。

```sh
# KiCad 9.0.7，KICAD_PYTHON 指向能 import pcbnew 的解释器
python3 -m pip install shapely sexpdata
./fabricate.sh --generate
# 保留 KiCad 手工编辑时用 ./fabricate.sh，先在编辑器重新铺铜
# orientation.csv 含源 URL，按料号缓存为 Cxxxx.json 后可离线重验
python3 rotations.py /path/to/package-cache
```
