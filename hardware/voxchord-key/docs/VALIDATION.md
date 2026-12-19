# Rev A 验证记录 · 2026-12-19

| 验证层 | 实际结果 |
|---|---|
| Swift 共享协议 | 在 snakehead 运行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`，120 项通过 |
| Mac 应用 | `IMIC_CONFIGURATION=debug ./scripts/build-mac.sh` 生成 arm64 VoxChord.app；本地构建目录，未安装或发布 |
| 信任撤销 | `./scripts/test-link-revocation.sh` 通过已有服务端回归 |
| 固件 | Zephyr v4.1.0、xiao_ble/nrf52840/sense、GNU Arm 14.2.Rel1 完整编译链接。占用 flash **177,728 / 806,912 B**，RAM **250,304 / 262,144 B**；UF2 起始 0x27000，文件 355,840 B。该 RAM 数含静态队列、密钥库堆及声明的线程栈；仍需实机栈水位测量 |
| C 客户端与 Mac 互通 | 原固件 link.c + Zephyr JSON / Base64 + Mbed TLS，与产品 Swift LinkServer 和临时 PairingStore 双向握手，无产品代码的假认证开关。测首次配对、重启令牌认证、20 B 分段写、23 B 分段读、逐样本核对 25 帧与混合字节序、重传末两帧、音频结束、带小数时间戳的心跳、加密 result 和前台切换保护 |
| 实际云 ASR | 上述固件 C 客户端主机构建向本分支产品 Mac 无界面程序发送系统合成语音，走真实识别服务，返回「把今天讨论的交互细节整理成一页说明。」。另运行仓库 test-link.sh，得到完整测试句。两次都禁用自动输入，真实麦克风和无线段仍须首板验证 |
| KiCad | 9.0.7 打开并导出自包含原理图和载板，ERC 0 错误/警告，DRC 0、未连焊盘 0、原理图与 PCB 封装差异 0；Gerber 与 Excellon 已导出；检查压缩包 CRC、铜离边、不同网络间距、天线窗口和摆件坐标 |
| 厂家 PCB DFM | 嘉立创初检后移开电池线焊点并重排丝印，再次上传专用 Gerber。修订包的 35 项制造规则合计 0 危险、0 警告；与焊盘和装配相关的 PDF 数据、参数回显差异及 ZIP 指纹见[厂家记录](JLC-DFM.md)。 |
| 机械 | 官方 KiCad 定 XY，OpenCascade 读厂家 STEP 获取板厚、USB 和声学件包络。FDM 和 SLA 两套刚体相交检查通过，四个按键位移均未碰壳、PCB 或电池；8 个 STL 封闭且有正体积 |
| 切片 | PrusaSlicer 2.9.8 实际为四个 FDM STL 导出 G-code。0.4 喷嘴，0.12 层高、0.20 首层、3 道外壁，启用支撑、3 mm brim；无支撑时键帽及透镜被识别为有悬空挤出/附着风险。G-code 与具体打印机相关，交付物为已定向 STL |
| 渲染 | Blender 根据实际 CAD 网格生成整机、顶视、爆炸和过按键中心的剖面 PNG；工程包络不表示完整元件外观、实际螺纹或电池电化学结构 |

UF2 的 USB VID/PID 是 Zephyr 样机默认值，GNU 链接器报告 LOAD segment RWX。硬件未刷写，未测系统唤醒、硬件熵供给、满负载 PDM + AES-GCM 性能或实测续航。

## 复验

```sh
# Xcode / macOS；参数为含 west 模块的 Zephyr 源路径
python3 hardware/voxchord-key/tests/interop.py /path/to/zephyr-work/zephyr --export-host-client /tmp/vk-client
# 可选：消耗一个真实 ASR 请求，使用合成语音。仅当允许产品读取日常凭据时加 --use-app-config
python3 hardware/voxchord-key/tests/cloud.py --use-app-config /tmp/vk-client build/mac.noindex/VoxChord.app/Contents/MacOS/iMic
# 重新导出生产资料，KiCad 9 CLI
hardware/voxchord-key/pcb/fabricate.sh
python3 -m pip install shapely sexpdata
python3 hardware/voxchord-key/pcb/fab_checks.py
```

## 首板待测

1. 验证模组具体批次、电池供应商图纸、USB 插头、SWD 夹具和 FDM/SLA 配合。中心、四角各按 100 次，开关不预压、松手可靠、键帽与法兰无卡滞；插拔 USB 后焊点与板座不松动。
2. 在限流台架测试上电与单节充电，再带实物电池测满电终止、保护动作、USB 边充边录、壳内温升和无 USB 深睡。按采购电池的允许温度和最大充电电流判定。
3. 在 0.3、1、3 m，开/合盖、手握及 2.4 GHz Wi-Fi 干扰条件记录实际 MTU、PHY、DLE、间隔、积压峰值和 RTT。先以 45 kB/s 合成负载测余量，再录满 600 s，核对 30,000 帧/9,600,000 样本，允许明确失败，禁止缺首字或截尾后提交。
4. 用 1 kHz 已知声源及语音测 PDM 左右选择、幅度与削顶、气流和网材插损。记录相同距离下裸模块/装壳对照。测试离线唤醒、错码、撤销、断线中止、切换前台、入睡再唤醒以及短按误触。
5. 在具有辅助功能授权的测试 Mac 输入框做真实硬件录音、ASR、润色和输入闭环，测试切换应用后保留文本。上述软件试验没有向本机用户文档输入内容。
