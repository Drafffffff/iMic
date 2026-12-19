# VoxChord Key · Rev B

**37 × 37 × 12.50 mm（含帽）**，单板 BLE 语音键。28 个器件都在顶面，外接带保护软包电池的两根线焊到 J1。首次经 SWD 写入整包，之后 USB-C 更新。Rev A 在上一级保持原样。

![VoxChord Key B](mechanical/renders/assembled.png)

**制造结论**　15 个料号在 2026-12-19 的国内商城 SMT 库存字段均覆盖 5 板净用量。核心 [E73 C356849](https://jlcpcb.com/partdetail/E73-2G4M08S1C/C356849) 的官方装配页要求标准型和 X 光检查，模组回流温度也限制了选线。已为标准型准备单片工艺框。**不能确认经济型直贴**，不得沿用 Rev A 的 DFM 结果。本版尚未上传或实物验证。

| 项目 | Rev A | Rev B |
|---|---|---|
| PCB | 30.60 × 31.55 × 0.80 载板和 XIAO | 34 × 34 × 0.80 mm，双层，单面全贴片 |
| 外形，含帽 | 37.5 × 36 × 14.55 | 37 × 37 × 12.50 mm，薄 2.05 mm |
| 含帽包围盒 | 19.64 cm³ | 17.11 cm³，减少 12.9% |
| 电子料 / 台 | 约 ¥165 | ¥49.45 商城标价合计 |
| 5 套均摊 PCBA | 约 ¥195 | 约 ¥113，按标准型估 |
| 5 套均摊整机 | 约 ¥265–318 | 约 ¥175–208 |

### 交付入口

- [电路、逐脚表、制造与装配方向](pcb/ENGINEERING.md) · [原理图 PDF](pcb/fabrication/schematic.pdf) · [KiCad](pcb/Key-B.kicad_pro)
- [标准线 1-up 工艺框](pcb/fabrication/Panel-Gerber.zip) 或 [成品单板](pcb/fabrication/Key-B-Gerber.zip)，配 [JLC BOM](pcb/fabrication/JLC-BOM.csv) 和 [JLC CPL](pcb/fabrication/JLC-CPL.csv)
- [单价、数量及五套料费](pcb/BOM.csv) · [厂家资料和库存快照](pcb/stock.csv) · [本地 ERC / DRC / 几何与旋转核对](pcb/fabrication/reports/)
- [装配与打印](mechanical/ASSEMBLY.md) · [参数化模型](mechanical/model.py) · [SLA 网格](mechanical/stl/) · [FDM 网格](mechanical/stl-fdm/)
- [装配](mechanical/renders/assembled.png) · [正视](mechanical/renders/face.png) · [爆炸](mechanical/renders/exploded.png) · [按键剖面](mechanical/renders/section.png)
- [编译、烧录与 USB 更新](firmware/README.md) · [空白板 SWD HEX](firmware/artifacts/factory.hex) · [应用 UF2](firmware/artifacts/application.uf2)

### 五套预算

Rev A 与外购件区间沿用立创交付可行性报告的国内预算，[上代采购清单](../docs/SOURCING.md)记录 XIAO 约 ¥160。Rev B 料费按立创各商品详情页人民币展示单价 × 净数量，5 套 **¥247.261**。商品页展示价与 5 片实时报价、代采起订、损耗补料和阶梯价会有差异。

按[国内标准型示例](https://www.jlc-smt.com/help_document/id/4018.html)做可替换的预算，工程费 150、钢网 50、7 个扩展料各 8、预留裸板 40，均按五套分摊。每板 127 焊点暂按 ¥0.01，U1 检查暂列 ¥3。由此 PCBA 为 49.4522 + (150 + 50 + 7 × 8 + 40) / 5 + 1.27 + 3 ≈ **¥112.92**。加打印 ¥42–58、成品电池 ¥12–25、螺钉及辅料 ¥8–12。上述数额是建模假设，未含运税、额外工装、特殊贴装、人工和烧录器。工厂报价应覆盖这些估算。

### 验证与首样门槛

- KiCad 9.0.7 单板 ERC、含网表比对的 DRC、工艺框 DRC 均为零违规，未连焊盘和封装差异均为零。独立核对 135 引脚、123 顶膏开口、两套坐标与 Gerber 钻孔。8 类非阻容器件逐焊盘对照立创 EDA 库，机台库零度仍需试贴预览。
- CAD 交叠、四个按键位置、8 个封闭体、PrusaSlicer 2.9.8 导出和 Blender 实模四视图通过。Zephyr 应用与 Adafruit 引导编译通过，HEX / UF2 一致性与 CRC 通过。
- 在本工作树运行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`，120 项通过。运行 `python3 ../tests/interop.py /path/to/zephyr`，C 客户端与 Swift LinkServer 通过首次配对、令牌重连、分片、16 kHz PCM、重传、结束、心跳和结果传输。未经过实际射频或麦克风。
- 建议获准后先做官方 DFM、SMT 预览和核价。重点查标准型接单、模组底部焊点及回流、J2 壳脚补膏、MIC 声口、原点和方向、分板净距及透柱最小收件。首件先做限流台架和极性检查，再实测充电终止、壳内温升、USB 双向枚举与二次更新、待机唤醒、拾音、按键手感及装壳射频。沿用 [Rev A 端到端测试项目](../docs/VALIDATION.md)。
