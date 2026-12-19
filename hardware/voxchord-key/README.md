# VoxChord Key · Rev A

单键 BLE 语音终端。按住橙键讲话，松手由 Mac 识别、润色并依现有权限输入。主板采用 Seeed XIAO nRF52840 Sense，无排针、独立双层载板、100 mAh 级带保护电池。整机含按键 **37.5 × 36.0 × 14.55 mm**，载板 **30.60 × 31.55 × 0.80 mm**。电池仓覆盖两份不同版本的真实成品电池图纸。

![装配外观](mechanical/renders/assembled.png)

| 交付 | 入口 |
|---|---|
| 协议、链路预算、交互、续航假设 | [系统架构](docs/ARCHITECTURE.md) |
| 淘宝已核型号、采购差异、成本及嘉立创下单参数 | [采购与制造](docs/SOURCING.md) · [嘉立创官方 DFM 复检](docs/JLC-DFM.md) |
| 原理图、载板、制造包 | [KiCad 工程](pcb/VoxChord-Key.kicad_pro) · [电路图 PDF](pcb/fabrication/schematic.pdf) · [Gerber + 钻孔](pcb/fabrication/VoxChord-Key-gerber.zip) |
| 物料、贴片数据、模组底焊盘与调试窗 | [整机 BOM](pcb/BOM.csv) · [JLC BOM](pcb/JLC-BOM.csv) · [JLC CPL](pcb/fabrication/JLC-CPL.csv) · [引脚图表与后装工艺](pcb/ENGINEERING.md) |
| 外壳、导柱、透镜、印字 | [参数模型](mechanical/model.py) · [FDM STL](mechanical/stl/) · [SLA STL](mechanical/stl-sla/) · [尺寸及装配](mechanical/ASSEMBLY.md) |
| 外观与结构预览 | [顶视](mechanical/renders/face.png) · [爆炸图](mechanical/renders/exploded.png) · [剖面](mechanical/renders/section.png) |
| 固件与桌面 | [Zephyr 工程与首次配对](firmware/README.md) · [样机 UF2](firmware/artifacts/voxchord-key.uf2) · [产品 LinkServer](../../mac/LinkServer.swift) |
| 测试结果与首板待测项 | [验证记录](docs/VALIDATION.md) |

本地完成了固件交叉编译、C↔Swift 互通、真实云 ASR、载板 ERC/DRC 与 FDM 切片。机械、电池、天线和 USB 的最终适配以首板为准。本目录可独立供机械和板厂审图，固件构建需要同一仓库的共享协议源。
