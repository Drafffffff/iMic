# 采购实核与嘉立创打样

核对时间为 2026-12-19，币种与商品变体分别记录。淘宝搜索的起始价可能属于普通 nRF52840 或裸电芯。以下链接指向已经选过的 SKU。

| 物料 | 本次看到的商品 | 工程判定 |
|---|---|---|
| U1 | 淘宝「原装进口开发板代理商」，选 **nRF52840 Sense BLE麦克风和imu** 后显示有货，券后 ¥160、优惠前 ¥161。商品 966666165561，SKU 5911766181405 | 商品与 BOM 均为 Seeed 102010469，无预焊排针。到货核验板厚、MIC1、四个 SWD 点和 BAT0 坐标。不要选 Plus、普通版或焊排针版。[淘宝已选 SKU](https://item.taobao.com/item.htm?id=966666165561&skuId=5911766181405) · [原厂 SKU](https://www.seeedstudio.com/Seeed-XIAO-BLE-Sense-nRF52840-p-5253.html) |
| BT1 指定电池 | PKCELL LP401230 带 PCM，A3 规格；Adafruit 1570 为同系列已知零售采购项，零售价 $5.95。包体包络覆盖这两份图纸，末端接线需匹配整机线束 | 设计采购条件为 1S 3.7 V、4.20 V CC/CV、带保护、已知最大充电电流覆盖实测充电器上限、双线短引出；成品尺寸含保护板与绝缘，最大 13.0 × 32.5 × 4.3 mm。原厂 A3 标准充电 0.5C、最大 105 mA；同型号存在不同批规，采购按对应规格书。[PKCELL A3 规格书，页 3、9](https://www.batterypkcell.com/uploads/LP401230-105mAh-3.7V-20191219.pdf) · [Adafruit 1570](https://www.adafruit.com/product/1570) · [零售电池图纸](https://www.mouser.com/datasheet/2/737/1570datasheet-932789.pdf) |
| BT1 淘宝待验证替代 | 「凯为卓越科技」商品 691806161487，选 **两线带保护板**，SKU 6144152394138。页面标 3.7 V、110 mAh，有货，预售 5 天内发货，¥2.50，页面运费 ¥8（随地址变动） | 页面品牌为「001」，未提供该 SKU 的带板实测长宽厚、最大充电电流和充电终止电压资料。尚不能认定为 PKCELL 同款或批准装机。供应商资料到齐并通过首件充电及尺寸检查后方可列为替代。[淘宝已选 SKU](https://item.taobao.com/item.htm?id=691806161487&skuId=6144152394138) |
| SW1 | Alps SKRPACE010，C139797，4.2 × 3.2 × 2.5 mm，2.55 N，0.20 mm | [Alps 规格](https://tech.alpsalpine.com/e/products/detail/SKRPACE010/) · [立创商城](https://www.lcsc.com/product-detail/C139797.html) |
| D1 | Nexperia PESD5V0S1BA,115，C19224，SOD-323，双向 5 V | [厂家数据表](https://assets.nexperia.com/documents/data-sheet/PESD5V0S1BA.pdf) · [立创商城](https://www.lcsc.com/product-detail/C19224.html) |

**成本口径。** 以 Seeed $15.90、Adafruit $5.95、开关/TVS 预算 $0.10–0.40、裸板摊销与打印五金胶材预算 $2–8 粗估，单套材料约 **US$24–30**。不含小批开机费、人工、运费和税。国内渠道主板实际选项约 ¥160；不能用未经验证的 ¥2.50 电池推导正式国内量产成本。嘉立创 SMT 库与商城库存独立，应在下单系统按 LCSC 编号确认当日可贴数量和方向。

## 嘉立创订单资料

| 项 | 交付值 |
|---|---|
| 裸板包 | [VoxChord-Key-gerber.zip](../pcb/fabrication/VoxChord-Key-gerber.zip)，只含载板铜层、阻焊、丝印、钢网、外形及钻孔等出图数据 |
| 下单参数 | FR-4，2 层，0.80 mm，1 oz，沉金，普通绿油白字，独立单板铣外形。外接矩形 **30.60 × 31.55 mm**，一款板。可选首批 5 片 |
| 孔与内槽 | 最小 PTH 钻孔 0.35 mm，最小单边焊环 0.20 mm，定位安装孔 Ø2.10 × 2，内铣窗口 4.17 × 4.16 mm |
| 铜 | 最窄 0.32 mm，实测平面最小异网间距 0.871 mm，铜到铣边最小 0.535 mm。嘉立创公开的 1 oz 常规 0.10/0.10 mm 和无铜槽 ≥1.00 mm 可覆盖 |
| 贴片 | [JLC-BOM.csv](../pcb/JLC-BOM.csv) 与 [JLC-CPL.csv](../pcb/fabrication/JLC-CPL.csv)，顶面 SW1、D1 两项。U1 和电池后装。由工厂按贴装服务类别添加工艺边/拼板 |
| 检查记录 | [KiCad DRC 与网表比对](../pcb/fabrication/reports/DRC.txt)、[独立几何抽取](../pcb/fabrication/reports/geometry.txt)、[ERC](../pcb/fabrication/reports/ERC.txt) |

厂家在线 PCB DFM 已执行，修订版的 35 项检查共 0 个危险、0 个警告。平台导出的 PDF 表面处理抬头与复跑时的沉金选项有差异，详见[厂家复检记录](JLC-DFM.md)。正式接单审稿及实物首板仍待完成。生产稿须能辨认 L 形外轮廓、两个机械孔和中心调试窗；工程包没有下单或付款。[嘉立创国内工艺总览](https://www.jlc.com/portal/vtechnology.html) · [无铜槽及 Gerber 要求](https://www.jlc.com/portal/server_guide_112.html) · [嘉立创 DFM](https://www.jlc-dfm.com/)
