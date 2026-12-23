# VoxChord 社交媒体推广方案（小红书 / X / 微信 / 抖音 / B站）

> 适用版本：**VoxChord v1.4.9**（仓库名 `iMic`，开源协议 GPL-3.0）  
> 核心定位：**一只手机，接管所有输入。** 多台 Mac 随时切换，任意输入框按住就说；给 Agent 下指令，下拉拨弦弹射想法。  
> 官方链接汇总：
> - 官网（中文）：`https://drafffffff.github.io/iMic/`
> - 官网（英文）：`https://drafffffff.github.io/iMic/en/`
> - Mac 版下载（最新 Release）：`https://github.com/Drafffffff/iMic/releases/latest`
> - iPhone 版安装（TestFlight）：`https://testflight.apple.com/join/BZmRwkZC`
> - GitHub 仓库：`https://github.com/Drafffffff/iMic`

## 首发短片 · 用 iPhone 回一条 Mac 消息

[播放竖屏成片](../design/social-media-mockup/editroom/VoxChord-Meeting-Vertical.mp4) · [打开 Editroom 工程](../design/social-media-mockup/editroom/VoxChord-Meeting.room)

12.8 秒，1080 × 1920。开场按住手机说出会议提醒，中段看 Mac 把口头语整理成消息，最后下拉拨弦发出。视频带中文字幕、合成示例读音和应用的芯片音效。演示界面保留了旧名 iMic，片内已标明更名。

### 小红书

**标题**　我把 Mac 的回车键做成了手机上的一根弦

明天评审，要提醒同事带原型。我按住 iPhone 说了句「嗯，明天下午三点开会，然后记得把原型带上」。松手，Mac 输入框里就剩一句干净的提醒。看一眼，往下拨一下手机上的橙色弦，消息就发出去了。

这个小工具叫 VoxChord，原名 iMic。代码放在 GitHub，搜 Drafffffff/iMic 就能找到。#独立开发 #Mac效率工具 #语音输入

### 抖音

**标题**　看最后那一下，手机上的弦就是 Mac 的回车键

按住说话，松手看字，下拉发送。开声音听最后那一声，正好是消息发出去的瞬间。#Mac技巧 #开源工具 #VoxChord

### 微信视频号

**标题**　用 iPhone 给 Mac 上的同事回一句会议提醒

「明天下午三点开会，记得带上原型。」这条消息是在手机上说的。Mac 整理好文字后，我看了一眼，再用手机拨弦发送。Mac 版和 iPhone 测试版的入口都在 VoxChord 官网。

### X

I put my Mac’s Return key on a string. Hold to dictate on iPhone, check the message on Mac, then pull down and release to send. Here’s a 13-second demo of VoxChord, my open-source voice input app. [Get VoxChord](https://drafffffff.github.io/iMic/en/)

### B站动态

**标题**　给 Mac 做了个拨弦回车键，录一条消息给你看

前半段留意 Mac 输入框里的「嗯」和「然后」，松手后它们会被润色掉。后半段看 iPhone 上的弦，往下拉再松手，Mac 才收到回车。源码和安装说明都在 [GitHub](https://github.com/Drafffffff/iMic)。

**置顶评论备用**　Mac 端从官网下载安装，iPhone 端通过 TestFlight 安装。语音识别用自己的阿里云百炼 Key，服务商可能收费。[安装入口](https://drafffffff.github.io/iMic/)

---

## 一、社媒推广相关 Skills 调研清单

本地当前未安装专门的社媒运营/文案/发布类 Skill。通过 `skills.sh` 检索，筛选出与这 5 个平台最匹配、社区使用量较高的开源 Skills，后续如需自动化配图、排版、写脚本或一键发布，可按需安装：

| 适用范围 | Skill 名称 | 用途说明 | 安装命令 |
| :--- | :--- | :--- | :--- |
| **通用社媒内容** | `social-content` (67K installs) | 跨平台社媒内容策略、钩子设计、多平台改写 | `npx skills add coreyhaines31/marketingskills@social-content -g -y` |
| **小红书配图** | `baoyu-xhs-images` (32.3K installs) | 专门生成小红书风格信息图/多图轮播卡片 | `npx skills add jimliu/baoyu-skills@baoyu-xhs-images -g -y` |
| **小红书种草/标签** | `seeding-content-creation` / `hashtag-optimization` | 小红书种草文案结构与热门标签优化 | `npx skills add vivy-yi/xiaohongshu-skills@seeding-content-creation -g -y` |
| **Twitter / X 发布** | `baoyu-post-to-x` (29.6K installs) | 排版与发布推文 / Thread（支持配图与视频） | `npx skills add jimliu/baoyu-skills@baoyu-post-to-x -g -y` |
| **Twitter / X 写作** | `x-writer` (1.3K installs) | 面向独立开发者的 X 爆款推文与 Thread 写作 | `npx skills add ognjengt/founder-skills@x-writer -g -y` |
| **微信公众号排版/发布** | `baoyu-post-to-wechat` (35.3K installs) | Markdown 转公众号排版并推送草稿箱 | `npx skills add jimliu/baoyu-skills@baoyu-post-to-wechat -g -y` |
| **微信公众号写作** | `wechat-article-writer` (3.3K installs) | 微信公众号长文结构化写作 | `npx skills add iamzhihuix/happy-claude-skills@wechat-article-writer -g -y` |
| **抖音脚本** | `douyin-viral-content` (1.7K installs) | 抖音爆款短视频脚本与前 3 秒钩子设计 | `npx skills add vickyhan924/self-media-script@douyin-viral-content -g -y` |
| **通用短视频脚本** | `short-form-video-script` / `hook-writer` | 15–60 秒短视频分镜、口播节奏与开头钩子 | `npx skills add social-media-skills/skills@short-form-video-script -g -y` |
| **封面与配图** | `baoyu-cover-image` (33.1K installs) | 为公众号、B站、小红书批量生成高点击率封面 | `npx skills add jimliu/baoyu-skills@baoyu-cover-image -g -y` |

> 说明：B站目前在 `skills.sh` 上主要是抓取/字幕/分析类工具（如 `bilibili-cli`、`bilibili-subtitle`），尚无专门的“B站推广写作”类高星 Skill，建议结合 `short-form-video-script` + `baoyu-cover-image` 使用。

---

## 二、项目核心卖点与现有素材盘点

### 1. 差异化核心卖点（按传播穿透力排序）
1. **给 AI Agent 下指令的“无线拨弦遥控器”**：Vibe Coding / 用 Claude Code、Cursor、Codex 时，不用一直趴在键盘上，靠在椅背上拿 iPhone 按住说话，文字同步落进 Mac 任意输入框，**下拉拨弦直接弹射回车发送**。
2. **极客硬件质感 + 解压交互手感**：黑底荧光橙 Metal 示波器、像素字体（类 Teenage Engineering / 复古仪器美学）、**弦手势**（下拉发射回车 / 上拨删字连删 / 左右移光标 / 拉顶清空）、**润色扫光+火花**、**8-bit 芯片音效**。
3. **一只手机，多台 Mac 随时切换**：公司 Mac、家里 Mac、Mac mini / MacBook 记住配对后一键切换，任意能打字的输入框（终端、IDE、浏览器、微信/Slack）都能落字。
4. **AI 润色 & 趣味风格**：口语自动变干净的 Agent 指令/书面语；支持**终端命令模式**（说人话直接变单行命令，且不自动执行更安全），还内置文言文、废话文学、翻译腔等自带传播梗的模式（支持百炼 / DeepSeek / 自定义兼容服务）。
5. **开源 & 隐私直连**：GPL-3.0 开源、无自建中转服务器、局域网直连逐帧 AES-GCM 加密（Wi-Fi 受限时支持蓝牙兜底）、自带自己的 API Key（BYOK）、Mac 版已过 Apple 公证。

### 2. 现有媒体素材清单（可直接复用）

| 素材路径 | 分辨率 / 比例 | 时长 / 帧率 / 大小 | 声音 | 画面内容 | 推荐用途 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `site/assets/video/hero.mp4` | 1400×1120 (5:4) | 9.6s / 60fps / 908KB | 无 | 按住说话 → 同步落字 → 润色扫光 → 下拉发射 | X 主视频、B站开场、抖音拼接 |
| `site/assets/video/hero-mobile.mp4` | 720×900 (4:5 竖屏) | 9.6s / 60fps / 667KB | 无 | 竖屏完整流程演示 | **小红书首条短视频 / 实况封面**、抖音/视频号素材 |
| `site/assets/video/string.mp4` | 1280×960 (4:3) | 12.5s / 60fps / 1.1MB | 无 | 弦手势：移光标 → 连删 → 顶部清空 → 下拉回车 | 各平台“手感”展示片段 |
| `site/assets/video/polish.mp4` | 1280×960 (4:3) | 8.7s / 60fps / 589KB | 无 | Mac 输入框口语润色扫光 + 端点蓄能 + 火花 | 小红书/抖音“治愈特效”切片 |
| `site/assets/video/sound.mp4` | 1280×960 (4:3) | 11.1s / 60fps / 706KB | **有 AAC** | 发送/到达/润色/删除/清空/回车 芯片音效 + 方块声波 | **抖音/小红书 ASMR 音效钩子**、X 展示细节 |
| `docs/media/demo.gif` | 800×640 (5:4) | 9.7s / 15fps / 4.8MB | 无 | 完整流程动图 | **微信公众号内嵌动图**（<10MB 直接可用） |
| `site/assets/img/*.png` | 1400×1120 / 1280×960 / 720×900 | 静态高清帧 | - | 各功能高光帧 | 小红书轮播图、公众号配图、B站封面底图 |
| `site/assets/icons/og.png` | 1200×630 | 静态封面 | - | 官网分享卡片 | X 链接预览卡、公众号次图 |
| `site/assets/pixel/testflight-qr.svg` | 矢量二维码 | - | - | iPhone TestFlight 扫码安装 | 公众号文末、B站视频结尾（小红书/抖音勿放二维码） |

> ⚠️ **发布前重要提醒（务必处理）**：  
> 经检查，现有 `site/assets/video/*.mp4`、`site/assets/img/*.png` 和 `site/assets/icons/og.png` 均生成于更名之前，画面左上角仍显示旧名 **`iMic`**（`og.png` 还显示旧标语与 `1.4.4`）。  
> - **强烈建议**：正式对外推广前，用项目自带脚本（如 `./scripts/site-demo.sh`、`tools/site-og.swift`）重新导出 **VoxChord** 品牌视觉素材。  
> - **若想马上发**：文案里顺带一句“原名 iMic，现已更名 VoxChord”，避免观众点进 GitHub 仓库 `Drafffffff/iMic` 或看到界面水印时产生困惑。

---

## 三、分平台推广内容方案

---

### 1. 小红书（图文为主 + 1 条竖屏音效短视频）

**平台策略**：小红书吃**高颜值视觉（黑橙极客风）+ 真实效率痛点（Mac 党 / 程序员 / AI 重度用户）+ 解压手感**。切忌放外部链接和二维码（会限流），引导“看置顶评论 / GitHub 搜 VoxChord 或 iMic”。

#### 方案 A：图文笔记（主打「Vibe Coding / 效率神器」—— 首发主推）
- **备选标题（3 选 1）**：
  1. `把 iPhone 改造成 Mac 无线语音键盘，写代码彻底解放双手！`
  2. `开源免费！给 AI 下指令终于不用敲键盘了，下拉拨弦直接发射`
  3. `受够了一边写提示词一边狂敲键盘，我给自己做了个黑橙拨弦语音输入器`
- **配图规划（6 张，建议 3:4 或 4:5 竖版）**：
  - 图 1（封面）：`hero-mobile.png`（或实拍：桌搭背景下，手拿 iPhone 显示橙色示波器，后面是 Mac 屏幕光标正在打字），顶部加粗字：`把 iPhone 变成 Mac 无线语音遥控器`。
  - 图 2：实拍/拼图对比 —— 靠在椅背上对着手机说话 vs Mac 终端/Cursor 实时出字。
  - 图 3：`string.png` 标注解说四向拨弦手势（↓发射回车 / ↑删字 / ↔移光标 / ⇡清空）。
  - 图 4：`polish.png` 展示“润色扫光+火花”效果 + 口语变终端命令对比（`列出当前目录包括隐藏文件` → `ls -la`）。
  - 图 5：多台 Mac 切换 + 趣味润色模式卡片（Agent 指令 / 终端命令 / 文言文 / 翻译腔）。
  - 图 6：开源免费 + 局域网直连隐私架构图（无中转服务器、自备百炼 Key、3 步上手）。
- **正文文案**：
  ```text
  最近重度用 AI 写代码/写文档，发现一个特别割裂的事：
  脑子里想法一大堆，但一直趴在键盘上打 Prompt 真的很累……而且我桌上还有两台 Mac 要来回切。

  于是自己写了个开源小工具叫 VoxChord（之前叫 iMic）：
  核心就一件事——把 iPhone 变成所有 Mac 的无线语音输入器 🎙️

  几个我自己用得最上头的细节：
  1️⃣ 按住就说，任意输入框落字
  终端、Cursor、微信、浏览器、文档全都能直接输入，多台 Mac 一键切换。

  2️⃣ 像弹吉他一样「拨弦」控制键盘
  说完不想伸手碰键盘？在手机上直接拨这根橙色荧光弦：
  ↓ 下拉松手：像弹弓一样把消息「发射」出去（回车）
  ↑ 上拨：删字，按住连删
  ↔ 左右滑：精准移动 Mac 光标
  ⇡ 拉到顶：清空当前输入框

  3️⃣ AI 润色 + 扫光特效 + 8-bit 芯片音
  口语自动去掉“嗯啊那个”整理成干脆的指令；切到「终端命令模式」，说一句“列出当前目录包括隐藏文件”，直接帮你打好 `ls -la`（不会自动执行，安全感拉满）。
  润色完成时，Mac 输入框里还会有一道光扫过去，配上很解压的芯片音效 ✨

  4️⃣ 开源 & 隐私可控
  GPL-3.0 开源，没有中转服务器！iPhone 和 Mac 局域网直连逐帧加密（公司 Wi-Fi 隔离还能开蓝牙兜底），用的是你自己的阿里云百炼 / DeepSeek Key，安全透明。

  📱 需要：macOS 13+ & iOS 17+（TestFlight 免费装）
  💡 想体验的宝子看置顶评论，或者直接去 GitHub 搜「VoxChord / Drafffffff/iMic」就能下载~

  你们平时给 AI 下指令更喜欢打字还是语音？欢迎评论区聊聊，也欢迎提需求！
  ```
- **推荐标签**：`#独立开发者 #Mac神器 #效率工具 #AI编程 #VibeCoding #开源项目 #桌面搭配 #语音输入 #程序员日常`
- **置顶评论话术**：
  `开源地址在 GitHub 搜 Drafffffff/iMic（现已更名 VoxChord），Mac 版已过 Apple 公证直接装 DMG，iPhone 点官网里的 TestFlight 链接就行，自带 30 秒离线拨弦手感练习，没配 Key 也能先玩玩手感！`

#### 方案 B：竖屏短视频（主打「颜值 + 芯片音效 ASMR」—— 隔 2 天二发）
- **素材**：`hero-mobile.mp4` + `sound.mp4`（务必保留芯片原声！）+ 5 秒实拍手指拨弦。
- **标题**：`给语音输入做了个荧光示波器+8bit音效，打字突然变解压了`
- **文案**：突出“黑橙像素风 + 荧光示波器 + 每一根弦都有芯片音回响”，引导“想试手感的可以先下 iPhone TestFlight，内置 30 秒离线拨弦练习”。

---

### 2. Twitter / X（英文主推破圈 + 中文开发者圈）

**平台策略**：X 上极其吃 **Build in public、极客美学（Teenage Engineering 味）、Vibe Coding 工作流、60fps 无废话实机演示视频**。不要把链接放在主推文里（X 算法对带外链主帖降权），**链接全部放第一条回复（Reply）**。

#### 方案 A：英文主推贴 + Thread（面向全球 AI / Mac 极客圈）
- **主推文（配视频：`hero.mp4` 或 15 秒合集视频 `hero + string + polish + sound`）**：
  ```text
  I built an open-source app that turns your iPhone into a tactile wireless voice controller for all your Macs.

  Hold to speak into any field (Cursor, terminal, chat).
  Pull the phosphor string down to launch Return.

  Built for talking back and forth with coding agents without touching the keyboard. 🧵👇
  ```
- **Reply 1（交互手感细节，配 `string.mp4`）**：
  ```text
  I wanted voice input to feel like a physical instrument, not a boring dictation button.

  With the string gesture on iPhone:
  ↓ Pull down & release → launch Return
  ↑ Pull up → delete (hold to repeat)
  ↔ Slide sideways → move cursor on Mac
  ⇡ Pull to top → clear field

  Every gesture has a crisp chiptune echo (sound on in the next clip).
  ```
- **Reply 2（AI 润色 + 扫光 + 音效，配 `polish.mp4` 或 `sound.mp4`）**：
  ```text
  Built-in AI polish turns rambling speech into clean prompts or one-line shell commands ("list current directory with hidden files" → `ls -la`, never auto-executed).

  When polish finishes, a light sweeps across your Mac text field with sparks.
  ```
- **Reply 3（架构与隐私 + 下载链接）**：
  ```text
  Privacy-first & BYOK (GPL-3.0 open source):
  • Direct LAN link with frame-by-frame AES-GCM encryption (+ Bluetooth fallback)
  • Zero relay servers — your API keys stay on your Mac (Model Studio / DeepSeek / custom)
  • Switch between multiple Macs anytime
  • Apple-notarized Mac app + iPhone TestFlight (includes a 30s offline feel test)

  Website: https://drafffffff.github.io/iMic/en/
  GitHub: https://github.com/Drafffffff/iMic
  TestFlight: https://testflight.apple.com/join/BZmRwkZC
  ```

#### 方案 B：中文推文（面向中文独立开发者 / AI 圈）
- **主推文（配 `hero.mp4`）**：
  ```text
  开源了一个做给自己的小工具 VoxChord：用一只 iPhone，接管所有 Mac 的语音输入。

  写代码给 Agent 下指令时，手不用一直放键盘上：
  • 多台 Mac 随时切换，终端/IDE/聊天任意输入框落字
  • 拨弦手势：下拉弹射回车、上拨连删、左右移光标
  • AI 润色扫光 + 终端命令转换 + 8-bit 芯片音
  • 局域网直连逐帧加密，无中转服务器，自带 Key，GPL-3.0

  Mac 已过公证，iPhone 走 TestFlight，链接放楼下 👇
  ```
- **Reply 1**：附上中文官网、GitHub Releases 和 TestFlight 链接。

---

### 3. 微信生态（公众号长文 + 视频号 + 朋友圈）

#### 3.1 微信公众号（深度图文，承接长尾搜索与转发）
- **备选标题**：
  1. `我开源了一个 Mac 语音输入器：拿 iPhone 拨根“弦”，把想法弹射给 AI`
  2. `一只手机接管所有 Mac 输入：开源免费的极客语音遥控器 VoxChord`
- **文章结构与素材嵌入**：
  1. **痛点引入（150 字）**：AI Agent 时代，我们的输入从“敲代码”变成了“说需求”。但对着电脑说话体验割裂、多台 Mac 切换麻烦、语音识别完还得伸手按回车删错字。
  2. **一图看懂（嵌入 `docs/media/demo.gif`，4.8MB 直接上传）**：一句话介绍 VoxChord。
  3. **为什么它“有手感”？（嵌入 `string.png` + `polish.png` + `sound.png`）**：
     - 拨弦四向手势（为什么做成类似弹弓/琴弦的物理阻尼感）
     - 输入框扫光特效（怎么在 macOS 上做到不侵入应用却有“改好了”的视觉反馈）
     - 8-bit 芯片音效
  4. **不只是语音转文字：5 种润色模式**（直接用官网的 5 组前后对比做成卡片表格：Agent 指令 / 终端命令 / 文言文 / 废话文学 / 翻译腔）。
  5. **隐私与安全底线（打消技术人顾虑）**：无中转服务器、局域网直连 AES-GCM 逐帧加密、蓝牙兜底、Key 只存在自己 Mac 上、前台应用切换自动中止输入防误触。
  6. **3 步上手指南（嵌入 `testflight-qr.svg` 转 PNG 二维码）**：
     - 放官网地址、GitHub 地址（公众号正文不可直链外网，用文末“阅读原文”放官网链接 `https://drafffffff.github.io/iMic/`，正文给出可复制链接与 TestFlight 二维码）。

#### 3.2 微信视频号（40–50 秒，与抖音同源竖屏剪辑）
- **差异化调整**：视频号用户偏职场/开发者/技术管理者，语速比抖音稍稳一点，演示手机与 Mac 配对后的输入流程。谈到隐私时，说明两台设备直连，Mac 会将音频发给用户配置的百炼识别服务。
- **引流方式**：视频号评论区置顶链接或引导关注同名公众号回复“VoxChord”自动下发下载链接与百炼 Key 配置指南。

#### 3.3 朋友圈（3 条不同风格，按需选发）
- **风格 1（极客克制版，配 1 张实拍图或 `hero.png`）**：
  > 业余时间打磨了一个开源小工具 VoxChord：用 iPhone 当多台 Mac 的无线语音输入器，做了个荧光橙拨弦手势，说完下拉直接把指令弹射给 AI。局域网直连、无中转服务器、GPL-3.0 开源。Mac 党/写代码的欢迎试用拍砖，地址放评论区。
- **风格 2（轻松种草版，配 `demo.gif` 转短视频）**：
  > 每天跟 Claude/Cursor 聊天敲键盘敲累了，干脆给自己做了个“语音弹弓”——对着手机说，字直接飞进 Mac 输入框，润色完还有一道扫光特效，下拉一下发射回车。已经过 Apple 公证开源放出来了，iPhone 装个 TestFlight 就能玩。
- **风格 3（转发公众号用语）**：
  > 开源新作 VoxChord v1.4.9：一只手机，接管所有 Mac 输入。从荧光示波器、拨弦手势到局域网加密直连，整理了篇完整介绍，欢迎 Mac 朋友体验~

---

### 4. 抖音（15–30 秒高完播短视频）

**平台策略**：前 **3 秒必须直接给强视觉+强听觉刺激**（不要从“大家好今天介绍一款软件”开始！），节奏紧凑，字幕大而清晰，突出**“像乐器一样解压”+“说人话变代码/文言文”**的反差感。

#### 25 秒爆款分镜脚本（竖屏 9:16）

| 时间 | 画面（实拍 + 录屏画中画） | 声音 / 音效 | 口播词（精简有力） | 屏幕大字字幕 |
| :--- | :--- | :--- | :--- | :--- |
| **0–3s** | 实拍特写：黑橙荧光示波器随声音跳动 → 手指向下拉弦松手，Mac 屏幕消息瞬间“嗖”地发出去 | **直接用 `sound.mp4` 的芯片发射音！** | “你见过能像弹弓一样，把话弹进电脑里的输入法吗？” | **把想法“弹”进 Mac？** |
| **3–10s** | 远景实拍：人瘫在椅子上拿 iPhone 说话，远处 Mac 的 Cursor/终端同步逐字打出 | 轻快电子 BGM 起 | “我开源了个工具叫 VoxChord，拿 iPhone 就能无线接管你所有 Mac 的输入框。写代码给 AI 下指令，手都不用碰键盘。” | **一只 iPhone 接管所有 Mac** |
| **10–16s** | 切入 `string.mp4` + 实拍手指：左右滑移光标、上拨连删、拉顶清空 | 芯片叮咚交互音 | “最爽的是这根弦：左右滑移光标、上拨连删、下拉直接发射回车，每个动作都有 8-bit 音效。” | **↓回车 ↑删字 ↔移光标** |
| **16–22s** | 切入 `polish.mp4`（扫光+火花特效）+ 屏幕弹出对比：`列出隐藏文件` → `ls -la`；`今天有点累` → `今日稍倦，明日再续` | 润色扫光音效 | “说完自动 AI 润色，还会闪一道扫光特效。说人话直接变终端命令，甚至能给你翻译成文言文。” | **AI 润色扫光 + 终端命令/文言文** |
| **22–25s** | 展示开源图标 + 手机扫码/切换 Mac 画面 | BGM 收尾 | “VoxChord 已开源，Mac 和 iPhone 的安装入口在官网。” | **VoxChord · GPL-3.0** |

- **发布文案**：`把 iPhone 变成 Mac 无线语音遥控器，给 AI 下指令下拉直接发射！项目已开源，还带 8-bit 芯片音效和扫光特效 #程序员 #Mac神器 #AI工具 #开源 #黑科技`
- **评论区置顶**：`开源项目名：VoxChord（GitHub 搜 Drafffffff/iMic），支持 macOS 13+ 和 iOS 17+，自带免费 TestFlight 体验，里面有 30 秒离线拨弦练习！`

---

### 5. B站（3–5 分钟深度演示 + 极客幕后）

**平台策略**：B站科技区/软件区观众最吃**“硬核实测 + 真实开发故事 + 不藏私的技术细节 + 坦诚讲局限性”**。把“为什么这么做”“怎么解决真实痛点”讲透，极易收获三连与 GitHub Star。

#### 视频标题（3 选 1）
1. `【开源】为了更爽地给 AI 下指令，我把 iPhone 做成了 Mac 的“拨弦”语音遥控器`
2. `耗时数月！我做了一款 Teenage Engineering 质感的 Mac 无线语音输入器【VoxChord 开源】`
3. `打字也能有机械手感？开源一个 iPhone→Mac 荧光示波器语音输入神器`

#### 封面设计建议（16:9，1920×1080）
- 左侧深黑背景放大 iPhone 的**橙色荧光示波器+拨弦特写**；
- 右侧是 Mac 终端/Cursor 里正在**扫光润色**的输入框；
- 顶部/左下高对比度白色大字：`开源！iPhone 接管 Mac 输入` + 橙色角标 `拨弦发射`。

#### 4 分钟完整结构大纲
1. **0:00–0:30｜高能实机一镜到底**：不要铺垫，直接演示靠在椅背上对着 iPhone 说一段复杂需求 → Mac Cursor 实时上屏 → 扫光润色 → 下拉拨弦发射给 Agent → 顺手切到另一台 Mac 发条微信。
2. **0:30–1:15｜为什么做 VoxChord？**：聊聊多台 Mac 切换痛点、传统语音输入法在终端/IDE 里的别扭之处，以及为什么想给“语音输入”注入物理乐器的手感。
3. **1:15–2:20｜核心功能逐个实测**：
   - 任意输入框投递（Chat / IDE / Terminal 实测）
   - 拨弦四向手势 + 8-bit 芯片音效（专门留 5 秒纯享音效）
   - AI 润色扫光 + 5 种风格实测（重点演示“终端命令模式”只输出不自动执行的安全设计，以及文言文/翻译腔的整活效果）
4. **2:20–3:15｜硬核技术与隐私细节（B站最加分环节）**：
   - Metal Shader 写的荧光示波器与波形渲染
   - 局域网直连 + 逐帧 AES-GCM 加密 + 蓝牙兜底机制
   - 为什么坚持 BYOK（无中转服务器、不碰用户数据）+ 前台应用切换保护防误输入
   - 坦诚交代当前前提与限制（需要 macOS 13+/iOS 17+、自备百炼 Key、不同应用下实时预览的兼容策略）
5. **3:15–3:50｜3 步上手演示 & 开源号召**：演示下载公证版 DMG、装 TestFlight、6 位码配对（贴出 TestFlight 二维码），求三连和 GitHub Star，邀请大家提 Issue / PR。

- **推荐分区**：`科技 → 软件应用`（或 `科技 → 极客DIY`）
- **标签**：`开源项目, Mac软件, 效率工具, AI编程, 独立开发, 语音输入, iPhone技巧, 程序员`
- **简介 & 置顶评论**：完整放置 GitHub 仓库、中英文官网、TestFlight 链接、百炼 Key 获取步骤简述与常见 FAQ 入口。

---

## 四、推荐执行节奏与“一鱼五吃”工作流

为了把录制和运营成本降到最低，建议按下面 4 步推进：

1. **Step 0（素材刷新，约 20 分钟）**
   - 用 `./scripts/site-demo.sh` 和 `tools/site-og.swift` 重新生成带 **VoxChord** 新品牌名的视频和 `og.png`。
   - 额外用手机架实拍 **1 段 60 秒桌搭实机素材**（重点拍：手指拨弦 + 远处 Mac 屏幕同步落字扫光 + 芯片音效清晰收音）。
2. **Step 1（Day 1：同步首发破圈）**
   - **上午**：发布 **X / Twitter**（英文 Thread + 中文贴）+ **GitHub Release / README 检查**。
   - **中午**：发布 **小红书方案 A（图文）** + **微信朋友圈**。
3. **Step 2（Day 2–3：长内容与短视频跟进）**
   - **微信公众号** 发布深度图文（嵌入 `demo.gif` + TestFlight 二维码），同步转发朋友圈和开发者群。
   - 把 Step 0 的实拍素材 + `string.mp4` + `polish.mp4` + `sound.mp4` 剪成 1 条 25 秒竖屏短视频，**一鱼三吃**分发到 **抖音、微信视频号、小红书（方案 B）**。
4. **Step 3（Day 4–5：B站深度收口）**
   - 结合前 3 天各平台评论区高频问题（如“Windows 支持吗？”“能用本地 Whisper 吗？”“费用贵不贵？”），在 **B站 4 分钟视频** 里顺带解答，形成完整闭环并沉淀长尾流量。
