# iMic 开发文档

本文面向开发者，保留构建、实现、验证与发布说明。安装和日常使用请看 [用户说明](../README.md)。

## 目录导航

- [实现概览](#实现概览)
- [下载与安装](#下载与安装)
  - [官网演示视频](#官网演示视频)
- [源码构建环境](#源码构建环境)
- [快速开始](#快速开始)
  - [1. 构建并安装 Mac 端](#1-构建并安装-mac-端)
  - [Mac 常见问题](#mac-常见问题)
  - [Mac 设置分页](#mac-设置分页)
  - [2. 构建 iPhone 端](#2-构建-iphone-端)
  - [3. 配对](#3-配对)
  - [4. 使用](#4-使用)
- [设计](#设计)
- [目录](#目录)
- [开发验证](#开发验证)
- [重新打包发布文件](#重新打包发布文件)
- [蓝牙兜底](#蓝牙兜底)
- [实时预览与润色](#实时预览与润色)
- [波形复看](#波形复看)
- [调试日志](#调试日志)
- [音频可靠性](#音频可靠性)
- [已知边界](#已知边界)
- [许可](#许可)

## 实现概览

[官网与帮助](https://drafffffff.github.io/iMic/) · [下载 Mac 版](https://drafffffff.github.io/iMic/#download)

把 iPhone 变成 Mac 的语音输入键。按住底部横条说话，松开后文字直接落进 Mac 当前应用。

- **iPhone 端**：SwiftUI，黑色 + 橙色像素界面，按住说话、上滑取消、触感反馈。
- **Mac 端**：菜单栏应用。保留 Brick Mic 的百炼 ASR、辅助功能输入与权限处理，传输层改为 Apple 原生 Bonjour + Network.framework。
- **链路**：优先局域网 Bonjour + TCP；复杂网络下可启用蓝牙 GATT 字节隧道。Curve25519 交换临时密钥，六位配对码建立信任，之后用设备令牌派生 AES-256-GCM 会话密钥。音频由自己的 Mac 发送至百炼识别；仅在开启润色时，完整文字才发送至选定服务，不经过 iMic 服务器。
- **中心弦**：44 个圆环由频段峰谷主导形状，低频居中、向两侧对称展开，避免人声能量长期偏在左侧。声音通过连续速度的惯性包络起落，不靠整体缩放或降低采集频率制造缓动。两端固定；下拉时弦身光滑弯曲，圆环随切线倾斜、轻微拉伸，上下轨道一起弯曲而非整块平移。松手后，弦首次向上穿过中线时才发送回车，并同步播放短弓弦释放声；重新抓住可取消待发动作。上拨删除、保持上拉加速连删、左右滑动移动光标。上拉过程中受力点和附着文字持续跟随手指左右移动，两端仍固定。继续向上拉可将弦拉入屏幕顶部渐亮的橙色清空区，进入后立即请求清空当前输入框，碰顶震动并短暂停住，弦与附着文字消隐后弦再强力弹回；长拉伸时圆环收细防交错，上拉按距离产生逐渐加重的齿感；同次触摸只触发一次，Mac 确认清空才显示成功。无法核验的自定义编辑器/终端会提示失败，不盲发全选删除。
- **实时文字与波形**：iPhone 用 Apple Speech 提供本机实时文字；大字从手指正上方的录音横条顶边出现，横向随触摸位置移动，松手后的识别尾字沿用最后位置，沿飞行过程缩小，到波形时为整个生命周期的最小尺寸。落点有约 160ms 的暖白短弧与短促火花；下拉时，所有附着文字和接触位置随张力一起提亮、呼吸。首次向上过中线排队发送回车后，文字在一帧内整批爆发，以弓箭离弦的高初速扇形射出，随拉力和弦速增强，随后按简化空气阻力轻微减速；每次弹射独立随机散布方向、速度、倾角与轻微中段弧线；采用类似 AE 图层开关的快门曝光采样，字形的位移、缩放、旋转和透明度一起参与模糊，不额外叠加清晰字形，起飞瞬间短闪、拉伸；字号和视觉粒子数随文字量、屏宽调整，最多均匀抽样 64 个视觉字形（不截断正文），不排队分波或残留历史长尾迹；发射时还会从弦上崩出少量方形余烬，部分先弹起、部分从飞行中的字上脱落，随后受重力下落并由近白冷却为橙色、闪烁熄灭（总数有上限，减少动态效果时不出现）；波形原位回弹，RX01 保持静态。字形在后台串行生成，使用单通道 Metal 图集和按页批量绘制，复用弦的显示时钟，不逐字创建视图。减少动态效果时保留静态文字和拉力亮度，不飞入、不旋转、不循环闪烁。视效不改识别正文，也不依赖 Mac 是否显示实时预览。
- **待机节能**：前台待机保持连接与屏幕常亮，但不开启麦克风；按住时启动采集，松手后保留约 5 秒热启动窗口，之后关闭输入引擎并释放音频会话。连续输入仍保留 150ms 预录；久置后首次按住存在设备启动时间，以开始录音的触感为准。声音、手势和新文字会立即唤醒高刷新率；主页停止操作后保留约 40 秒环境动效，再用 4 秒逐渐减弱并减速至静态，静置阶段使用 30Hz，最终停止显示回调。减少动态效果时跳过环境动效；隐藏页面和后台立即暂停。触感引擎允许系统自动休眠。
- **文字转换**：可选 DeepSeek 官方、百炼 或自定义 OpenAI-compatible 服务；支持 Agent 指令、终端命令、文言文、废话文学、翻译腔五种模式，正经说话、阴阳怪气、萌系暴击、暴躁吐槽四种语气，以及中 / 英 / 日 / 韩四种输出语言。iPhone 修改当前 Mac 的偏好，收到 Mac 明确确认才表示保存；服务、Key、模型和地址留在 Mac。[模式与提示词说明](POLISH.md)。

## 下载与安装

从 [GitHub Releases](https://github.com/Drafffffff/iMic/releases/latest) 下载：

- `VoxChord-<版本>-macOS-universal.dmg`（1.4.9 及更早为 `iMic-<版本>-…`）：macOS 13+，同时支持 Apple Silicon 与 Intel。打开镜像，把 `VoxChord.app` 拖入「Applications」，再从应用程序中启动。
- `iMic-1.4.5-iOS-unsigned.ipa`：iOS 17+ 的 iPhone 真机包，**未签名，不能直接点击安装**。需通过 AltStore、SideStore、Sideloadly 等工具，用自己的 Apple ID/开发团队重新签名；也可以按下方步骤从源码安装。个人团队通常需要每 7 天续签。
- `SHA256SUMS.txt`：下载两个安装包和此文件到同一目录后，运行 `shasum -a 256 -c SHA256SUMS.txt` 校验完整性。

Mac 公开包使用 Developer ID（KE CHENG, 5H39F98ND4）签名并已通过 Apple 公证，下载后可直接打开。首次启动会打开两步设置窗口（百炼 Key → 权限）；本地网络与蓝牙授权提示可能在后续使用时出现。

iOS Release 不是免签包，也不是 TestFlight/App Store 分发；不包含发布者的个人描述文件、设备清单或签名私钥。百炼和可选 DeepSeek Key 均由使用者自行配置。

TestFlight 发布使用独立的签名归档流程，见 [TestFlight 发布说明](TESTFLIGHT.md)。当前 GitHub 的未签名 IPA 不等于 TestFlight 构建；[测试版上手说明](TESTFLIGHT-QUICKSTART.md)与[隐私说明](PRIVACY.md)可供测试者阅读。

### 官网演示视频

`site/assets/video/` 里的演示视频由真实 App 录制合成，`./scripts/site-demo.sh` 可以一键重新生成（需要 Xcode、ffmpeg、带 Pillow 和 numpy 的 Python，以及已安装 iMic 的辅助功能授权；连接 iPhone 时在真机上录制，首次需批准 "iMic Demo Capture" 的摄像头权限）。过程中 Mac 演示窗口会在主屏幕中央出现，请勿操作电脑。

## 源码构建环境

- Mac：macOS 13+，Command Line Tools（`xcode-select --install`），百炼 API Key；无需完整 Xcode 或 XcodeGen。
- iOS 构建：Xcode（含 iOS 17+ SDK）与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)；使用 Homebrew 时可运行 `brew install xcodegen`。
- iPhone：iOS 17+，与 Mac 在同一 Wi-Fi。
- 无需路由器端口映射；Bonjour 在同一局域网内发现设备。

## 快速开始

### 1. 构建并安装 Mac 端

```bash
./scripts/install-mac.sh --build
```

构建后安装到 `/Applications` 并打开。可加 `--no-open` 跳过打开，或用 `--dry-run` 预览操作；也可分两步运行 `./scripts/build-mac.sh`、`./scripts/install-mac.sh`。没有 Apple Development 证书时使用 ad-hoc 签名，每次重建后需重新添加辅助功能授权；可通过 `IMIC_SIGNING_IDENTITY` 指定证书。

开发产物默认位于 `build/mac.noindex/`，模拟器与真机派生目录分别为 `build/ios.noindex/`、`build/ios-device.noindex/`，避免被 Spotlight 当作额外应用收录。正式入口只使用 `/Applications/iMic.app`；安装脚本把旧版本备份为 `~/Library/Application Support/iMic/backups/时间戳/iMic.app.zip`，不再留下可启动的备份副本。

首次启动、未配置百炼 Key，或尚未完成设置且辅助功能未授权时，会打开两步设置窗口：

1. **百炼 API Key**：点「[获取百炼 API Key ↗](https://bailian.console.aliyun.com/?tab=model#/api-key)」后复制并粘贴 Key。iMic 通过一次只读的百炼模型列表请求校验并保存，不发送音频或文字。已有 `DASHSCOPE_API_KEY` 会自动填入并校验。
2. **权限**：「辅助功能」必需，用于向当前应用输入文字；「屏幕录制」可选，仅用于润色扫光。点「去开启」首次显示 macOS 系统授权提示，之后打开系统设置；iMic 不修改 TCC，也不自行批准权限。开启屏幕录制后系统可能要求重新打开 iMic，重新打开后向导会回到这一步，直到点「完成」。

一个百炼 Key 同时用于识别与润色，新安装默认使用百炼润色；DeepSeek 官方与自定义服务仅在设置中配置。iPhone 配对不在向导内，首次配对在主窗口显示六位配对码。随时可从菜单栏 iMic →「设置… → 高级 → 重新打开设置向导…」重新打开。

### Mac 常见问题

- **辅助功能开关已开但不生效**：重装或更新后签名变化可能导致旧授权失效。在系统设置列表中选中 VoxChord（旧版本显示为 iMic），点「−」移除，再回到向导点「去开启」。
- **从 DMG 或下载目录运行**：触发 App Translocation 时，iMic 会提示先移到「应用程序」，再从那里启动。
- **Key 保存与读取**：所有在 iMic 中输入的 Key 保存于 `~/Library/Application Support/iMic/credentials.json`，目录权限 `0700`、文件权限 `0600`，仅当前用户可读；不使用钥匙串，也不再写入 shell 配置。每个服务依次读取此文件 → 进程环境变量 → `~/.zshenv`、`~/.zprofile`、`~/.zshrc`、`~/.bash_profile`、`~/.bashrc`、`~/.profile`、`~/.config/fish/config.fish` 中的字面量赋值（只解析，不执行）。百炼使用 `DASHSCOPE_API_KEY` / `BAILIAN_API_KEY`，DeepSeek 官方使用 `DEEPSEEK_API_KEY`，自定义服务使用 `IMIC_CUSTOM_POLISH_API_KEY`，不跨服务代用。
- **iPhone 找不到 Mac**：确认在同一 Wi-Fi，并在「系统设置 → 隐私与安全性 → 本地网络」允许 VoxChord；必要时在 Mac 设置中开启蓝牙兜底。
- **卸载**：退出 VoxChord，删除 `/Applications/VoxChord.app`（旧版本为 `/Applications/iMic.app`）与 `~/Library/Application Support/iMic`（Key、配对令牌和备份）；可选执行 `defaults delete com.drafffffff.imic` 清除偏好。

完成设置后，启动默认只显示菜单栏图标；再次从 Finder 打开或点击图标可显示主窗口。「设置 → 通用」可以开启启动时显示主窗口，以及登录时启动。登录项只允许在「应用程序」中的 iMic 配置，并以系统登录项的实际状态为准。

右键菜单栏图标可查看连接状态、开关 AI 润色或切换转换模式；这些设置会同步给 iPhone。「设置…」快捷键为 ⌘,，设置分页可用 ⌘1…⌘5 切换。已配对时，主窗口以等待设备自动连接为主；「配对新 iPhone…」再展开配对码。

### Mac 文本历史

菜单栏「文本历史…」（⌘Y）或主窗口左下角打开。每轮录音结束（含已输入、未输入及中断）都会记录原始识别、最终文字、时间、目标应用和模式；可按文字或应用名搜索，分别复制原始/最终文字，删除单条或清空全部。数据只在本机 `~/Library/Application Support/iMic/history.jsonl`；`--headless` 测试不写入，`--ui-preview=history` 使用临时目录与示例数据。

### 自定义词库

设置 › 词库（⌘6）管理专有名词、人名和术语。词条保存在 `~/Library/Application Support/iMic/vocabulary.json`（目录 `0700`、文件 `0600`），按百炼热词规则在本地校验：含非 ASCII 字符时不超过 15 个字符，纯 ASCII 时空格分段不超过 7 段，最多启用 2000 个，权重 1–5（默认 4）。

- 识别：`BailianASR` 在 run-task 的 `parameters.vocabulary` 中发送当前润色模式适用的启用词条（即时热词）；词库为空或关闭「识别时使用词库」时不写该字段。百炼在 `task-started` 之前以 `task-failed` 拒绝时，换新任务不带词库重试一次，音频仍在本地队列中不丢失。
- 润色：`PolishOptions.systemPrompt(glossary:)` 在系统提示词末尾追加 `<glossary>` 专有名词表，只保护写法；词库为空时提示词逐字不变。
- 导入导出：纯文本，每行 `词条[<Tab>权重[<Tab>模式,模式]]`，模式为 `all` 或 `agent,terminal,classical,waffle,dubbed`，`#` 开头为注释。
- 测试：`--headless --vocabulary-file=<纯文本>` 只读取该文件，不读写用户词库；`IMIC_TEST_VOCAB=<文件> ./scripts/test-link.sh` 会转交此参数。无界面运行会额外打印 `VOCABULARY recognition=<条数>` 与 `ASR_RAW <原始识别>`。`--ui-preview=settings-vocabulary` 使用内存中的示例词条。

### Mac 设置分页

设置窗口分为「通用」「百炼」「iPhone」「权限」「高级」「词库」，可用 ⌘1…⌘6 切换，并记住上次停留的分页。百炼页的一个 Key 同时用于识别与润色；识别模型只读，地域与业务空间地址在高级页配置。Key 默认遮挡，可查看和验证；外部来源默认只读，点「改用 iMic 保存的 Key」后编辑，验证通过后才写入配置文件。未修改的外部 Key 不会被复制。

服务验证使用只读模型列表，不发送录音或转写正文，也不调用付费推理；具体模型的调用权限与效果仍以实际使用为准。自定义服务须提供 OpenAI 兼容的 `/models` 验证接口。切换到未配置 Key 的来源时会显示警告，失败保留原文。

### 2. 构建 iPhone 端

文字着色器在构建期编译。若 Xcode 提示缺少 Metal Toolchain，先执行一次：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -downloadComponent MetalToolchain`。

```bash
./scripts/build-ios.sh --run
```

会生成 `ios/iMic.xcodeproj`、应用图标，并在第一个可用的 iPhone 模拟器上安装启动。

真机安装：

```bash
./scripts/install-ios-device.sh
```

脚本会自动识别已连接的 iPhone、用当前 Xcode 登录的 Personal Team 构建并安装。首次安装后需要在 iPhone 上信任开发证书：

**设置 → 通用 → VPN 与设备管理 → 开发者 App → Apple Development: … → 信任**

个人团队签名 7 天后过期，到期重新运行脚本即可；登录付费开发者账号后可改为一年期。

若无法自动发现开发团队，可从 Xcode 的「Signing & Capabilities」确认 Team，并显式指定：`IMIC_DEV_TEAM=你的团队ID ./scripts/install-ios-device.sh`。仓库不绑定发布者的个人团队。

### 3. 配对

iPhone 首次打开会进入可恢复的 WELCOME → MAC → LINK → PAIR → PRACTICE → READY 引导。需要 macOS 13+ 的 Mac 和自己的百炼 API Key，识别会产生费用。MAC 页通过接力、共享或复制把 [下载页](https://drafffffff.github.io/iMic/?from=ios#download) 送到电脑；也可先离线练习五种手势，不录音、不向电脑发送。点击「开始寻找 Mac」才请求本地网络，READY 点「开始使用」后依次请求麦克风和可拒绝的语音识别权限。设置 → GUIDE 可重新练习或获取 Mac 版。已配对老用户直接进入主页；进行中的引导始终恢复。

Mac 窗口显示六位配对码。iPhone 点击顶部电脑名称进入「连接电脑」二级页面，查看当前目标、附近电脑与已记住的 Mac；首次选择后输入六位码。右上角像素设置图标打开设置页，直接显示连接与 AI 润色配置，并提供波形复看入口。各台令牌分别保存在 iPhone 钥匙串与 Mac 的 `~/Library/Application Support/iMic/paired.json`；切换不会删除旧配对，且只重连明确选定的电脑。录音或识别中切换须先确认取消，旧会话不会交给新 Mac，已识别文字仍可复制。

### 4. 使用

在 Mac 上点进任意输入框，按住 iPhone 底部橙色横条说话：

- 松开：结束录音并完成识别；开启实时预览后，支持范围核验或键盘兼容模式的目标可在录音期间逐字输入，完整识别和润色再差量更新本轮内容。
- 上滑后松开：取消本次输入。
- 少于 0.5 秒的误触会被忽略。
- 单次最长 10 分钟，到达上限会提示并自动提交；音频补发日志与队列跟随同一上限，波形复看仍只保留每次前 60 秒。
- 中心弦：等待 Mac 识别、润色、扫光与最终输入全部完成并确认就绪后才能拉弦；下拉松手只启动回弹，首次向上穿过中线时才发送回车并播放发射声；上拨超过阈值后松手删除一字，保持上拉约 0.4 秒开始连删，之后约 1.8 秒内从每字 180ms 加速至 50ms；松手、明显下移或回到阈值以内停止。左右滑动移动光标。
- Mac 设置页可开关蓝牙兜底、三个弦手势、实时预览与文字润色，并配置润色来源、Key、模型与完整地址。iPhone 点击右上角像素设置图标，即可在同一页调整润色开关、模式、语气与输出语言。开启实时预览后，支持范围验证的目标应用可边说边输入临时文字，最终识别和润色只修订本轮内容。

## 设计

- **背景**：保留极淡网格与中轴，不绘制屏幕边缘角标，避免与 iPhone 圆角冲突。
- **iPhone 主界面**：像素重构字标、小字设备入口和像素齿轮组成紧凑顶栏；状态词退为中等字号，操作说明统一为 10pt。弦和局部刻度成为中心，整体位置略低；底部录音条固定，识别内容继续收起。HUD 短弧、局部扫光与状态线复用活动显示时钟，录音和手势期间更新，停止操作 40 秒后渐隐并停钟；减少动态效果时关闭移动强调。
- **协议**：Bonjour 服务 `_imic._tcp`，TCP 长度前缀帧。控制消息与 20ms PCM 音频共用一条连接，天然有序。
- **加密**：ECDH（Curve25519）+ HKDF-SHA256，首次配对用六位码加盐，之后用 32 字节设备令牌；每帧 AES-256-GCM 独立随机 nonce，篡改即断链。
- **音频**：原生 `AVAudioSinkNode` 输入经有界队列、串行重采样转为 16 kHz 单声道 PCM16；频谱使用 32ms 重叠窗，随新 PCM 更新，不再等待 tap 约 100ms 的批次。传输仍为每帧 320 采样 / 20ms。Mac 端缓冲 0.5 秒后开始流式上传百炼，松开即提交。
- **输入**：Mac 记住录音开始时的前台应用，只在识别完成且前台未变化时用 Unicode 键盘事件输入，不覆盖剪贴板。
- **隐私**：不保存录音或识别正文；本地只缓存最近 3 次频谱可视化用于复看，超过 24 小时的缓存会在读取或保存时清理，可随时清除。配对令牌仅存本机。

## 目录

```
shared/          iMic Link 协议（分帧、消息、ECDH、AES-GCM、配对码）
mac/             AppKit 菜单栏应用、Bonjour 服务、ASR、权限、文字输入
ios/             SwiftUI iPhone 应用、XcodeGen 工程配置
tools/           图标生成、端到端联调客户端
tests/           协议、ASR 流式边界与润色来源行为测试
scripts/         构建、安装、联调脚本
docs/            协议与架构说明
```

## 开发验证

日常 Mac 改动运行 `./scripts/test-core.sh`。它先校验中英文资源，再并行执行语音引擎、润色特效、Mac 构建和其余逻辑测试。每项只执行一次，输出各项耗时和总耗时。构建保存在 `build/mac.noindex/`。

该入口包含 CI 的四项检查（`swift test`、本地化、网站、Updater），也可以单独运行其中一项排查问题。

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
./scripts/test-l10n.sh
python3 tools/check-site.py
python3 -m unittest discover -s tests/Updater
./scripts/test-voice-engine.sh  # 音源互斥、焦点路由、失焦接管、浮层几何和交付
./scripts/test-input.sh         # 输入范围、清空保护、终端与 Unicode
./scripts/test-asr.sh           # 流式识别、乱序、修订与取消
./scripts/test-polish.sh        # 润色来源、地址和错误回退
./scripts/test-polish-effect.sh # 扫光定位与迟到响应隔离
./scripts/test-text-history.sh  # 历史读写、损坏行、搜索与删除
./scripts/build-mac.sh
```

### 按需联调和预览

链路、设备与真实识别按改动范围单独验证。iOS 的 `iMicUITests` 仅保留 `DemoCaptureUITests`，供 `scripts/site-demo*.sh` 采集演示。

```bash
# 前后台恢复与发现器生命周期（本机回环）
./scripts/test-ios-reconnect.sh --long-background
./scripts/test-ios-foreground-lifecycle.sh

# 独立测试窗口：真实本机 OCR + 扫光，模拟润色成功/回退（不调用云端）
./scripts/test-polish-effect.sh --visual
./scripts/test-polish-effect.sh --visual --fallback

# Mac 端无界面 + 真实 ASR 的端到端测试（使用 Mac 默认音频）
./scripts/test-link.sh

# App 界面预览
open build/mac.noindex/VoxChord.app --args --ui-preview=ready
xcrun simctl launch booted art.malette.imic.app --ui-preview=result

# Debug 专用弹射预览：自动装载文字，3 秒后弹射；可分别检查 8 / 120 / 1000 字
xcrun simctl launch --terminate-running-process booted art.malette.imic.app \
  --ui-preview=flight --debug-flight-count=120
# 可加 --debug-flight-origin=0.15 / 0.85 检查按钮左右触点（0–1，Debug 专用）
```

## 重新打包发布文件

```bash
./scripts/package-release.sh
# 可选：指定输出目录
./scripts/package-release.sh /绝对路径/输出目录
```

默认输出到 `build/release/`：Mac 通用版 DMG、未签名 iOS IPA 与 SHA-256 清单。脚本从 `VERSION` 读取版本，在隔离目录构建，不替换本机已安装的应用，不使用个人设备签名产物。两端源码版本号须与 `VERSION` 保持一致。

仅打包 iOS：`./scripts/package-ios.sh`。仅构建通用 Mac：`IMIC_ARCH=universal ./scripts/build-mac.sh`；开发用默认构建仍保留本机架构与本地签名行为。

## 蓝牙兜底

当公司网络或访客网络阻断 Bonjour / 同网段 TCP 时，可在 Mac 设置 →「BLUETOOTH FALLBACK」启用蓝牙 GATT 兜底：

- Mac 作为 BLE 外设，iPhone 作为 BLE 中心；音频与握手字节通过 GATT 隧道转发到 Mac 的 LinkServer，协议与加密不变。
- 首次使用需要允许 Mac 和 iPhone 使用蓝牙；macOS 若没有弹出授权，请在「系统设置 → 隐私与安全性 → 蓝牙」中允许 VoxChord。
- PCM16 加帧头与 AES-GCM 至少约需 34,050 字节/秒持续上行（不含 ATT 开销）；蓝牙性能受环境影响，不保证总能实时。发送按动态 MTU 持续排空，遇系统背压等待 ready，控制帧等待最后 ATT 确认；两端都有 64 MiB 队列上限，超限明确失败，不丢掉开头继续识别尾段。
- iPhone 在 TCP 约 3 秒内仍未建立时扫描已选择 Mac 的蓝牙身份特征；TCP 一旦建立立即取消该兜底定时器，等待用户输入配对码不再触发误降级。不会连接任意扫描结果。Mac 和 iPhone 需同时更新；首次先在同一 Wi-Fi 选择目标并配对。
- 2026-10-25 的 iPhone 16 Pro → Mac 纯 BLE 实测：ATT 上限 512 字节，有效上行约 18–22 KB/s，低于实时所需速率；5 秒、250 帧、80,000 样本最终完整到达并确认结束。该结果说明必须保留缓存和上传状态，不能把 BLE 当成低延迟主链路；它不是所有设备/环境的速度保证。
- 蓝牙队列只合并尚未开始发送的旧 `preview`，不替换已分片发送的加密帧，不跨越开始、结束或取消等控制屏障；音频逐帧保留，不通过丢帧缩短等待。
- 「连接电脑」页面明确显示当前是局域网还是蓝牙。蓝牙下长录音可能在松手后继续补传；空闲时可点「改用局域网」，只重连当前选定的 Mac，不在录音或上传期间换链路。手机区分蓝牙补传与局域网剩余音频，真实排空 `audio.end` 后才进入识别等待。

## 实时预览与润色

- 实时预览在新安装中默认开启，已有开关选择保留。一旦收到 iPhone 的 Apple Speech 增量预览，本次录音持续使用手机预览；停顿产生的百炼确认句不抢占手机来源，没有手机预览时才使用百炼流式结果。完整百炼正文在录音结束后统一校正，再可选润色。
- 在 Mac「设置 → 通用」开启实时预览后，点击「授权本地实时预览」申请语音识别权限。切换预览开关本身不会请求授权。拒绝后可从同一行进入系统设置。授权只供本机临时预览使用，端侧识别不可用时仍可使用百炼。
- **范围校验模式**：保留 Chrome、苹果终端等范围接口可靠目标的原有路径；核对前台应用、输入框、光标和本轮文字后，只修订变化尾部，不全选、不设置整框 `AXValue`。键盘投递后异步确认，等待期间合并最新预览。最终结果有独立的确认时间，不继承润色前的旧期限。
- **键盘兼容模式**：用户已授权用于 Rex、Otty、缺少范围接口的自定义编辑器，以及范围持续 1.5 秒无法同步的目标。Rex 和 Otty 的画面范围会在重绘时偏离 TUI 编辑光标；Codex（`com.openai.codex`，当前安装名为 ChatGPT.app）的富文本输入框虽声明范围支持，AX 修订可能留下选区并弹出格式工具栏；Electron 应用（Qoder、Cursor、VS Code、Claude 等）在润色扫光请求 `AXManualAccessibility` 后才暴露范围，但 Monaco/富文本输入框的真实光标异步移动，AX 尾部修订会落错位置、在结果后残留文字。这几类目标直接选择兼容模式，不主动设置 AX 选区；其他 ChatGPT 版本、Zed/VS Code 等缺少所需接口时自动选择。按本轮已投递文字计算退格与追加，不等待 AX 光标；界面显示「已投递」，日志记录 `mode=keyboard_compatibility`，不冒充已核验目标正文。
- **AX 失败回退**：设置或核验本轮尾部选区失败、且尚未尝试替换正文时，只有确认原文完整、选区仍属于本轮、焦点未变且用户未接管，才收起选区并立即切键盘兼容模式。尝试替换正文后，即使接口报错，也先回读新正文与光标，不重放同一次修订；无法确认则停止自动修改并保留完整结果。识别失败时，Mac 也保留最新临时转写供复制。
- 两种模式都监视手动按键、点击及应用切换；用户接管后冻结本轮，最终回写也不能绕过。iMic 自己的按键带独立来源标记，不读取或记录按键正文。兼容模式不能独立核验目标程序自行改稿或丢弃按键，仍有重复文字或误删原稿的风险；录音期间避免在目标编辑器中混合编辑。取消、失败与新会话取消旧任务，撤回本轮未确认尾部；兼容模式依据投递记录而非 AX 内容执行。
- 没有可用接管监视且范围不可核验时，只在结束后通过 Unicode 键盘事件投递最终结果。键盘兼容模式初次输入收起已知选区，选区不可读时不发送方向键，以免误接受编辑器的补全建议。
- iPhone 的 Apple Speech 在用户允许后独立运行；拒绝授权或不可用不阻塞百炼。每 55 秒滚动分段，保留之前正文；松手最多收尾 6 秒，但不阻塞 `audio.end`。Mac 收到完整百炼正文后忽略迟到临时预览。
- **Mac 润色扫光（测试）**：百炼完整识别与润色候选不提前更新结果区或目标输入框，保留此前实时文字。定位按三级进行：优先读取输入框自身的 AX 行范围（精确、约 30ms、无需屏幕录制权限），AX 行范围给出空矩形时改用 WebKit/Chromium 的文本标记接口，从光标向前逐行读取并核对正文；Electron 应用（Claude、ChatGPT、Cursor 等）会先请求开放辅助功能树。仍不可用时再用 OCR（按像素设置最小字高，失败后以灰度、增强对比、深色反相和放大重试一次；输入框内的字数统计等尾随文字不再导致匹配失败；两到五个字的短文本在输入框内只接受唯一的完全匹配；行首行尾少量误识别的字仍按整行画线；窗口级 OCR 忽略代码编辑器和终端的行号），单行输入框仍无结果时按框体垂直居中估算一行。Chrome 只有在 VoiceOver 等辅助技术开启时才提供文字几何，平时依靠 OCR。定位后立即按行扫光（单行 320ms，多行最多 440ms）：黑白扫描刃先后撤蓄力，再加速撞向行尾，接触瞬间短暂停帧并闪白，端点挤压回弹、整行轻微后坐并迸出短火花。每个段落只有一个橙色端点（段落最后一行的竖条），其余行只以白色细线收尾；状态三格灯只出现在最后一个端点。线宽随字号缩放，同一段落统一行高并对齐续行缩进。等待润色结果与文字投递结束；开始写入新文字的瞬间，所有横线与其余段落端点一起收拢消失，只留最后一个状态端点，润色前后的文字交替时不会有横线压在重排的文字上。拿到确认的最终布局后，新横线在各自的最终位置自上而下依次画出（一行变四行时可以看到四行逐一出现），最后一行画完时端点落到新位置，再收拢并沿阅读方向迸射；只有估算布局时不画横线，端点原地闪烁换位，任何元素都不跨行飞行。最终端点以文字末尾为中心、覆盖整行高度，盖住系统自带的插入光标，不会出现橙色端点与蓝色光标并排。特效不加黑色描边：按目标背景亮度选择配色（有屏幕录制权限时取输入框的一次小截图，否则跟随系统深浅色），浅色背景用接近正文墨色的横线、端点只带很淡的光晕，深色背景用近白横线与贴近线芯的窄橙色光晕；橙色（`#FF5B18`）只用于端点与少量火花，不使用渐变或大范围模糊。DeepSeek 10 秒截止回退百炼原文，最终只提交一次。收尾优先读取最终文字的实际行位置，否则重新 OCR；600ms 内仍无定位则按原文/结果的字宽、长度与换行宽度估算终点。估算只服务视觉，不证明输入成功。设置中的 `POLISH SWEEP · TEST` 可关闭特效、手动申请屏幕录制权限，需要 macOS 14+。启动时用生成样本后台预热 OCR；截图只在本机内存，不保存或上传，不设置 AX 选区定位。AX 无法找到输入框时，降级到所属窗口 OCR，支持普通窗口与浮动对话框；只匹配唯一的本轮可见正文，窗口模式不估算隐藏终点。无实时文字、无授权或定位不可靠时直接输入；终端宽字符跳过定位与后置采样。结果就绪立即交付，尚未完成的定位失效，已显示的扫光直接进入写入阶段。用户接管即停止本轮特效与自动修订，完整结果仍可复制。兼容输入模式的原有风险仍在。
- 未保存过开关时，能读取百炼 Key 就默认开启润色；明确关闭过的选择保持不变。来源默认「百炼（推荐）」，已有明确来源选择保持不变。在设置「百炼」页选择模式、语气与语言；其他服务来源及模型、地址放在「高级」。来源、开关和选项即时生效，Key 与地址等文本需在各自字段旁「验证并保存」，回车同样触发。关闭时提示尚未保存的草稿，每个来源分别记住模型与地址。
  - **DeepSeek 官方**：独立的 `DEEPSEEK_API_KEY`，默认 `deepseek-flash`（官方自动路由至 DeepSeek-V4.1-Flash-1214），请求使用 `thinking.type=disabled`，参见[官方 Chat Completions 文档](https://api-docs.deepseek.com/api/create-chat-completion/)。
  - **百炼**：复用「百炼」页的 Key（`DASHSCOPE_API_KEY` / `BAILIAN_API_KEY`），默认 `deepseek-v4.1-flash-1214`（旧默认 `deepseek-v4.1-flash` 首次启动自动迁移），请求使用顶层 `enable_thinking=false`。默认地址为北京 DashScope 兼容端点；其他地域或工作空间需在「高级」填入对应的完整 Chat Completions URL，Key 与地域须匹配，参见[百炼 文档](https://help.aliyun.com/zh/model-studio/deepseek-api)。
  - **自定义兼容服务**：独立的 `IMIC_CUSTOM_POLISH_API_KEY`，自行填写模型与以 `/chat/completions` 结尾的完整 URL。远程地址必须使用 HTTPS；只有本机 `127.0.0.1` / `[::1]` 可使用 HTTP。不跟随重定向，避免把 Key 转发到其他地址。
  - Mac 的三类 Key 保存于 `~/Library/Application Support/iMic/credentials.json`，不使用钥匙串、不写入 shell 配置；按服务依次读取该文件、进程环境变量与 shell 配置中的字面量赋值，不执行配置文件、不跨服务代用，详见「Mac 常见问题」。无效配置或请求失败回退完整识别原文，日志不记录 Key、请求地址或正文。
- iPhone 通过加密 `settings` 接收当前 Mac 的功能位与完整润色偏好；修改时发送 `polish.settings`，等待 `polish.saved` 明确确认。保存中禁用编辑，不把发送成功当成保存成功；离线或旧 Mac 不支持时不能修改。切换 Mac 或重连后重新读取权威状态，不自动重发旧目标的修改；手机不持久化第二套偏好，Mac 本地修改也会同步回显。Key 与服务地址不进入这些消息。
- 上传与最终识别分别计时；iPhone 的 `audio.end` 排空后才启动结果等待，Mac 从百炼 `finish-task` 送达后计算最终识别期限。失败或断线保留本机已识别文字，可从底部「查看结果」复制，不自动投递给新电脑。
- **终端命令**：已归入转换模式，把口述操作写成单行 zsh 命令（多步用 `&&` 连接），语气与语言选项保留但不生效。不会自动按回车；无法转换、超时或结果被拒绝时输入 `# 原话` 单行注释。模型可能生成不符合预期的命令，执行前请核对。
- **设置排布**：润色开关 → 转换模式 → 表达语气 → 输出语言，两端保持相同顺序。已移除强度及旧场景，语言只有中文、英文、日文、韩文，默认中文。模式和语气可组合，例如“文言文＋阴阳怪气”“翻译腔＋萌系暴击”；保留事实、条件、问题与请求，尽量保留原句和结构，只做必要的文体与局部语气调整，不大幅重写。详细规则见 [POLISH.md](POLISH.md)。

## 波形复看

- iPhone 点击右上角连接图标 →「波形复看」，可播放、暂停、重播、循环、导出 JSON 或清除缓存，不改变主界面布局。
- 缓存仅含 44 个频段、可视化响度、原始 RMS dBFS 与相对时间，最多 50Hz、每次 60 秒、最近 3 次；取消的录音不入库。不会缓存热启动窗口内的闲置音频、原始音频或识别正文。
- `MICROPHONE` 表示真实麦克风，`SYNTHETIC` 明确表示合成测试。数字静音为 `−∞ dBFS`，JSON 中编码为 `"-Infinity"`，应用会成对回解。RMS 是数字响度，不是校准声压。
- 复看使用同一 `TorusView` 与原始采样间隔，不启动麦克风、不联网、不向 Mac 输入文字。缓存位于应用容器的 `Library/Caches/iMicWaveforms/`，不备份。
- 开发构建支持 `--waveform-replay=latest`，或 `--waveform-replay=/应用容器内/导出文件.json`，可直接复看而不启动录音链路；发布构建不依赖该参数。
- DEBUG 界面预览新增 `--ui-preview=devices`，直接打开正式设备切换页面；不需要真实链路。


## 调试日志

- Mac：`~/Library/Logs/iMic/iMic.log`（超过 2 MB 自动轮换到 `iMic.1.log`）。
- iPhone：运行 `./scripts/pull-ios-log.sh`，日志会拉到 `build/logs/ios-iMic.log`。
- BLE 日志记录 MTU、`queued`、`bytesPerSecond` 与合并的预览数；TCP 日志记录建立时间、接口和配对阶段；润色日志记录来源、模型、安全的状态码与耗时，用于区分链路积压、识别和润色，不记录正文或凭据。
- 日志包含链路状态、会话号、音频序号、缺口/补发请求、ASR 阶段和字数；不记录令牌、音频内容或识别正文。

## 音频可靠性

- iPhone 在按下时立即发送 `audio.start`，Mac 立即显示「正在听」；音频仍经过 0.5 秒短按门限。
- iPhone 保留当前会话最多 600 秒的音频日志。Mac 发现首帧缺失或中间缺口时发送 `audio.need`，iPhone 从日志补发；补发完成前 Mac 不会把缺口之后的尾段先送去识别。
- Mac 不再因为一次缺口直接取消整次输入；`audio.end` 与本地帧数不一致时会先请求补发，再继续识别。
- 百炼上传队列按 600 秒录音有界保留，并区分上传排空与最终识别期限，避免固定总超时截断长句。
- 日志会记录 `preview`、`input`、`settings` 和 BLE 状态；实时预览和手势如果被设置关闭，会以 `ignored` / `off` 记录，不会误投递。

## 已知边界

- 需要 Mac 与 iPhone 在同一局域网；跨网段、AP 隔离或公司访客网络可能阻断 Bonjour。
- 识别依赖阿里云百炼 `qwen-audio-3.1-asr-flash-message`，需要网络与有效 Key。
- 自动输入需要 macOS 辅助功能权限；未授权时文字仍会保留在窗口与 iPhone 上，可复制。
- 当前一次只连接一台 iPhone；新手机会替换旧连接。

## 许可

Mac 端复用 Brick Mic 的实现，沿用 GPL-3.0。协议与 iOS 端为本次新增代码，随项目整体以 GPL-3.0 分发。

## 本地化

界面语言由系统首选语言决定（也支持系统的单 App 语言设置）：所有 `zh-*` 变体使用简体中文，其他语言使用英文；缺失资源回退英文。技术像素标签保持英文。不要添加 App 内语言开关。

- 唯一翻译源：`ios/iMic/Localizable.xcstrings`（源语言 `en`，包含 `en` / `zh-Hans`）。权限用途说明在 `InfoPlist.xcstrings`；`mac.*` 条目用于生成 Mac 同名 InfoPlist.strings key。
- Mac：`python3 tools/generate-l10n.py` 生成 `mac/Resources/{en,zh-Hans}.lproj/*.strings`，构建脚本复制到 App。仅使用 Python 和系统 Foundation，不依赖 `xcstringstool` 或完整 Xcode。
- 新增文案：先给 Catalog 添加中英文，再调用共享的 `L10n.text("English source")`。非 Text 的 String 也走此函数；iOS 内部使用 `String(localized:)`，Mac 内部使用 `NSLocalizedString`。带参数用 `%@` 与 `L10n.argument(value)`；数字由 NumberFormatter 按所选语言格式化。日期使用 DateFormatter 的模板或样式。相同英文但不同中文的条目用 `##语境` 后缀区分；英文兜底会去掉后缀。
- 不要在模型提示词中使用已本地化的显示名称。`promptTitle` / `promptExample`、`instruction` 和 `languageName` 是固定中文提示词输入。
- 跨设备错误：`shared/LinkStatusText.swift` 将稳定 `code` 映射为本地文案；新 iPhone 对未知/缺失 code 继续显示 Mac 的 message。新增 code 必须同步协议、两端和测试文档。
- 检查：`./scripts/test-l10n.sh`；生成物需要提交。`tools/l10n-exclusions.json` 按精确字符串 SHA-256 记录保留的中文及理由，新中文不能被路径白名单自动放过。
- 截图：先自行创建专用模拟器，再 `xcrun simctl launch <专用UDID> art.malette.imic.app --ui-preview=result -AppleLanguages '(en)'`。中文使用 `'(zh-Hans)'`，其他预览状态见代码。Mac 从本 worktree 的构建产物运行 `iMic --ui-preview=settings-general -AppleLanguages '(en)'`。不要安装覆盖正式 App。完成后关闭并删除自己创建的模拟器。

## 官网 CRT 效果

- 所有浏览器：`site/assets/css/site.css` 末尾的 `body::before`（扫描线）与 `body::after`（缓慢滚动的亮带）是固定在最上层、不接收点击的覆盖层；辉光只用于标题、橙色强调和交互状态。减少动态效果时停止滚动亮带。
- HTML-in-Canvas 增强：`site/assets/js/site.js` 末尾检测 `CanvasRenderingContext2D.prototype.drawElementImage`，支持时把首屏 `<h1>` 放进 `content="drawable"`（Chrome 155 之前为 `layoutsubtree`）的画布，逐帧叠加辉光、扫描线和亮带。`<h1>` 仍是真实 DOM，可选中、可被读屏读取。
- 该 API 目前是 Chrome 源试用（截至 Chrome 160）。站点已注册令牌（2026-11-01 注册，2027-03-02 到期），在两个页面的 `<head>` 中；到期前需在 Chrome Origin Trials 续期并替换。不加试用令牌时，只有开启 `chrome://flags/#canvas-draw-element` 的浏览器会看到画布效果，其余浏览器使用 CSS 效果。要对所有 Chrome 访客开启，需要发布者用自己的 Google 账号在 Chrome Origin Trials 为 `https://drafffffff.github.io` 注册 HTML-in-Canvas 试用，把得到的令牌以 `<meta http-equiv="origin-trial" content="…">` 加到 `site/index.html` 与 `site/en/index.html` 的 `<head>`。令牌到期或 API 再次变更时，按 [Chrome 的迁移说明](https://developer.chrome.com/blog/html-in-canvas-ot-changes) 更新。
- 本地验证画布路径：`"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --enable-blink-features=CanvasDrawElement --dump-dom http://127.0.0.1:8000/`，输出中应有 `data-crt="canvas"`。


## 官网匿名统计

2026-11-01 使用无需账号的 Globalping 中国大陆家宽探针实测：`cloud.umami.is/script.js` 的 HTTPS GET 在武汉联通、广州移动、芜湖联通均返回 200（229–333 ms）；`gateway.umami.is/api/send` 的带 Origin/请求头 OPTIONS 预检在武汉联通、广州电信、上海联通均返回 200（296–1627 ms）。[脚本测量](https://api.globalping.io/v1/measurements/2R0tHLwZYWJ57v9wn00021QF8) · [预检测量](https://api.globalping.io/v1/measurements/2GMJ5u15qcw8VIalv00021QF8)。这是当时这些线路的连通性结果，不代表所有大陆网络，也不代表已有真实站点接收数据；测量链接由服务临时保留，结果摘要同时写入 PR。

官网接入 Umami Cloud，默认关闭；只影响 `site/`，不在 App 中收集统计。无需 Cookie 横幅，脚本异步加载；只允许 `cloud.umami.is`（脚本）和 `gateway.umami.is`（上报）。服务未加载时的交互不缓存、不补报。`from_ios` 在脚本加载完成后发出一次，加载失败或超过 4 秒则仅派发页面内事件。`imic:track` 是当前页面内的调试/测试事件，即使统计禁用仍会派发，不产生网络请求。

启用由站点维护者自行完成（开发任务不会注册、登录或创建账号）：

1. 在 [Umami Cloud](https://cloud.umami.is/signup) 注册免费 Hobby 账号，完成邮箱验证，选择数据地域（本站已选 **US**）；该选项随后只读，参阅 [地域与保留说明](https://docs.umami.is/docs/cloud/faq)。当前免费档为 1 个网站、每月 100K 事件、保留 6 个月；属性也计入用量，见 [定价](https://umami.is/pricing)。
2. 添加站点，域名填 `drafffffff.github.io`，名称可用 `iMic`。中英文路径共用同一站点。在站点设置的 Tracking code 中复制 `data-website-id` 的 UUID。
3. 只填写 `site/assets/js/site.js` 顶部的 `ANALYTICS_SITE_ID = ""`；这是公开站点标识，不是 API Key，不要添加账号凭据，也不要再往 HTML 粘贴服务脚本。若需关闭，将常量恢复为空。
4. 按现有 Pages 发布流程上线。在真实官网、未开启 DNT/GPC 的浏览器查看 Network：应异步请求 `https://cloud.umami.is/script.js`，随后向 `https://gateway.umami.is/api/send` 上报。数据只有固定 `/iMic/`、`/iMic/en/` 路径和来源域名，不应出现查询参数或片段。在 Umami 站点的实时视图确认访问，再点击下载、展开 FAQ；在站点仪表盘 Events 中查看事件，在 Event data/Breakdown 选择 `placement`、`lang`、`result` 等属性。参阅 [事件接口](https://docs.umami.is/docs/tracker-functions)。
5. 用大陆真实网络复查脚本 **和** 上报请求成功并在后台出现数据。本机 HTTP 200 只能说明本机出口可达，不保证大陆各运营商或拦截器可达；失败时先保持 ID 为空，或评估自托管 Umami。

事件契约：`download_mac(placement, lang)`、`iphone_get(placement, lang)`、`share_to_mac(result, lang)`、`from_ios(lang)`、`language_switch(to, placement)`、`video_play(video)`、`sound_on()`、`faq_open(question)`、`scroll_depth(depth)`。属性全部为短字符串；FAQ 从 `"1"` 起，滚动档位为 `"25"/"50"/"75"/"100"` 且每次加载各一次。下载记录点击意图，不证明安装成功。分享每次操作完成后记录一个结果；用户取消计 `failed`，界面保持原有安静取消行为。视频只在点击播放控件时记录，自动播放、暂停和音效试听引发的播放不算 `video_play`。

```bash
# 在本 worktree 单独启动，端口按需调整；不要复用别人的服务。
python3 -m http.server 48763 --bind 127.0.0.1 --directory site
# 另一个终端
python3 tools/check-site.py
IMIC_SITE_URL=http://127.0.0.1:48763/ node tools/test-site-browser.mjs
```

浏览器脚本使用自己创建并关闭的 agent-browser 会话。启用场景在浏览器内拦截模拟生产域名，页面资源仍取自 `IMIC_SITE_URL`；临时注入测试 UUID，并模拟服务响应，不上传到真实统计服务。报告及 `imic:track` 样例在 `build/site-tests/`。本地地址、`file:`、DNT、GPC 均不得加载脚本。页面内测试钩子不是公共上报 API，不能通过派发 `imic:track` 向服务注入任意数据。

若改为自托管 Umami，需要服务器、HTTPS 和 PostgreSQL，以及备份与更新维护；保留 `track(name, props)` 和枚举契约，只更换适配层脚本/上报地址与站点 UUID，并同步精确域名白名单、隐私存放地和浏览器模拟。不要同时加载两种服务。

## iOS Bundle ID 与本地签名

发布/未签名归档和模拟器使用 `art.malette.imic.app`，UI 测试为 `art.malette.imic.app.uitests`；模拟器禁用签名。只有 `5H39F98ND4` 团队可签发布 ID。本地真机安装、官网演示默认为 `art.malette.imic.dev`，运行器由同一 `IMIC_BUNDLE_ID` 派生 `.uitests`。非发布团队请求发布 ID 时，脚本在构建和设备操作前退出，避免个人团队自动签名占用发布 ID。

```bash
# 只解析配置，不构建、不签名、不发现或操作设备
IMIC_DEV_TEAM=S889TFV5A4 ./scripts/install-ios-device.sh --dry-run
IMIC_DEV_TEAM=S889TFV5A4 ./scripts/site-demo.sh --dry-run
# 保护逻辑演示：必须报错退出
IMIC_DEV_TEAM=S889TFV5A4 IMIC_BUNDLE_ID=art.malette.imic.app ./scripts/install-ios-device.sh --dry-run
```

身份常量集中在 `scripts/ios-bundle-id.sh`，工程使用 `IMIC_BUNDLE_ID` 派生两个 target 的 ID，脚本不能直接覆盖 `PRODUCT_BUNDLE_IDENTIFIER`。`pull-ios-log.sh` 和真机采集默认读取 `.dev` 容器；如读取正式团队安装的 App，显式设置 `IMIC_BUNDLE_ID=art.malette.imic.app`。新 App 不继承旧应用配对数据，需要重新配对。Keychain service 名、共享日志子系统只是逻辑标签，没有共享 access group、App Group 或依赖 ID 的 URL scheme；默认钥匙串权限与容器仍按新 App 隔离。Mac 与本地 ad-hoc 签名的 `art.malette.imic.democapture` 不涉及 iOS 团队注册，保持原样。
