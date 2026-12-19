# VoxChord Key Rev A · 系统与互操作

按住橙键录音，松手提交。一次有效输入至少 0.5 秒，最长 600 秒。硬件采集单声道 PCM；Mac 负责百炼识别、可选润色、焦点核验和输入。本机无扬声器或振动马达，轻触开关提供机械反馈，RGB 导光柱显示状态。唯一外露操作件是 PTT，模组复位键位于壳内。

## 链路角色和桌面接入

| 层 | 本工程的入口 | 仓库中的依据 |
|---|---|---|
| 发现 | 硬件主动扫描服务 UUID，读取身份并匹配 USB 配置的 Mac UUID，再订阅通知 | [BLEBridge](../../../mac/BLEBridge.swift) 发布服务，订阅成功后建立 TCP 回环 |
| 上传 | 控制消息有响应写，音频用 Write Command，按实际 ATT MTU 减 3 拆分 | BLEBridge 按中心隔离，响应写等回环写完才确认 |
| 下载 | CCC 启用后接收 Notify；先组 5 字节头，再按长度组包 | [共享协议](../../../shared/iMicLink.swift) 和 [协议说明](../../../docs/PROTOCOL.md) |
| 信任 | 新连接临时 X25519、公钥原始 32 字节 Base64、HKDF-SHA256、AES-256-GCM | [LinkServer 握手与会话](../../../mac/LinkServer.swift) |
| 语音 | audio.start → sealedAudio → audio.end → state / result / failure | [Mac 接收、ASR、润色与输入](../../../mac/main.swift) |

本机是 GATT central/client，Mac 是 peripheral/server。服务为 `7E570000-7F4A-4C7E-9A2B-1C0D5E6F7A80`，同后缀的 0001 为上行、0002 为下行、0003 为只读身份。固件配置阶段从共享 Swift 文件提取 UUID 和 HKDF info。原有 iPhone/TCP、BLEBridge 和线上帧格式均可沿用。Mac 仅增加冷启动录音的前台应用检查。

首次配对时，在有线 USB CDC 工具中输入 Mac 当前六位码，保留前导零。工具默认从 Mac 配对文件只提取 macID。硬件在 RAM 保留配对码，生成随机 32 字节令牌。先用双方临时 X25519 共享值、SHA256(UTF8("iMic-pair-v1:" + code)) 作盐、info `iMic-pair-v1` 派生配对密钥，发送加密 pair。用配对密钥核对 paired 和目标 mac_id，切换到以令牌为盐和 Swift 的 session info 派生的会话密钥，收到认证的 ready 后一次写入 NVS。后续连接换临时密钥，以会话密钥执行 auth / ready。失配、撤销、超时或存储失败结束本轮，重新配对需要实物按键和 USB 码。身份特征仅作发现筛选。令牌保存在内部 flash；工程 UF2 面向受控样机，量产需确定固件签名、读出保护及维修擦除流程。

每帧独立 CSPRNG 12 B nonce，输出 nonce || ciphertext || 16 B tag。封包由大端 u32 负载长度和 1 B kind 引导。音频明文由小端 u16 session、大端 u32 seq、小端 u16 样本数、PCM16LE 构成。控制 0x01/0x02，音频 0x03。代码调用 Mbed TLS，测试直接跑相同 C 源码与 CryptoKit 对端。

## 链路预算

| 每 20 ms | 字节 |
|---|---:|
| 320 个 PCM16 单声道样本 | 640 |
| session / seq / samples | 8 |
| GCM combined 开销 | 28 |
| LinkWire 头 | 5 |
| 合计 | **681** |

每秒 50 帧即 **34,050 B/s，272.4 kbit/s**。ATT MTU 247 时每次 Write Command 可装 244 B，单帧按 244 + 244 + 193 发送，共 150 次写/秒。251 字节 LL 数据负载能承载 4 B L2CAP 头与 247 B ATT PDU。MTU 185 时每帧 4 次，MTU 23 时每帧 35 次。发起连接时请求 15–20 ms、latency 0、4 s supervision timeout，尝试 LE 2M PHY 与最大 DLE；最终参数由两端控制器决定。

15 ms 每事件平均须兑现 2.25 次有效写，20 ms 须兑现 3 次。以 15 ms、每事件 3 次和实际平均 227 B 计算，容量约 45.4 kB/s，余量约 33%。竞争、重传、双向控制、Mac 调度会消耗余量。没有要求最低 PHY 的协议捷径；无法排空时取消。首次实测要同时记录协商的 PHY、LL 长度、ATT MTU、连接间隔、每事件成功次数和队列高水位。Nordic 的实验基准并非本装配体实测。[Nordic BLE 数据吞吐测量](https://docs.nordicsemi.com/r/bundle/sds_s140/page/sds/s1xx/ble_data_throughput/ble_data_throughput.html)

4-bit ADPCM 理论裸数据约 8 kB/s，Opus 16–24 kbit/s 约 2–3 kB/s，均另含状态、包头与加密开销。两者需要能力协商及 Mac 解码；直接填入现有 PCM 字段会让 ASR 收到错误样本。A 版采用现有 PCM。PDM 请求 1.28 MHz / 80 = 16 kHz，使用 HF 晶振；实际采样时钟和幅度留给首板测量。

## 缓冲、前台与失败语义

- 硬件去抖、供电稳定后开 PDM。橙灯亮起即可讲话，按下到第一样本还包含 UF2 引导与麦克风启动时间。PDM 线程按 20 ms 采集，连续两块读到松手才停止。USB 接线时快速双击进入重新配对；普通按住仍可录音。
- 176 × 640 B RAM FIFO 提供 3.52 s 排队容量；后台握手和实时上传共用此队列。积压超限、PDM 读超时或密钥错误均取消整句。冷启动开始采集后 4 s 内未取得 ready 则不提交；较短的已松手语句也受此限。一次只允许一个 PTT 会话，结果或失败后回到 System OFF。
- 录音阶段限制单个下行控制包为 16 KiB，正常 result 阶段归还 FIFO 内存，支持协议最大 128 KiB 负载。写完成与识别完成分开。最后 16 帧的 PCM 可应 audio.need 使用新 nonce 补发，超过 320 ms 的缺口中断本轮。iPhone 的 600 s 全量日志不适用于这颗 MCU。
- Mac 现有逻辑在 audio.start 时捕获输入目标。为覆盖按键早于 ready 的时间，LinkServer 记录认证时刻，接收端跟踪前台激活和唤醒。如果最后一次激活进入认证前 4 s 至 audio.start 的窗口，本轮照常识别、保留文字，跳过目标绑定。选择稍早于按键的新应用也可能触发这项保守检查。产品名加设备 ID 前缀只收紧输入条件，认证仍走原有逻辑。使用本分支的 Mac 构建才能获得此保护。
- 收到 result 代表 Mac 完成处理；绿灯不证明已输入，因为结果可能由于权限或焦点变化保存在 Mac。无加密会话时不上送语音，无云重试缓存。再次按键即新会话。支持加密 ping/pong。

## 功耗和续航估算

100 mAh 以 80% 可用容量估算。设计预算录音及上行平均 8–15 mA，含 CPU、PDM、无线、LDO 和指示灯，对应 **5.3–10 小时等效累计录音**。日用示例为每天说 10 分钟（12 mA），20 次连接与等待各 5 秒（6 mA），其余 23.81 小时以 35 µA 休眠。每天约 3.00 mAh，约 27 天。若实测休眠 200 µA，同一使用模型只有约 11.5 天。这些值是待验证预算，未把芯片最低睡眠规格当作整机电流。首板用电池端电流记录仪积分，覆盖 USB 拔出、开机、采集、等待和静置各段。

## 验证边界

见 [验收记录](VALIDATION.md)。主机互操作测试把 BLE 无线替换为本地字节通道，使用产品固件的组帧、加解密、消息解析和 Mac 产品 LinkServer。真实射频、PDM、USB 充电、服务供应商 ASR 和实际输入需要连上样机验收。
