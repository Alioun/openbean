# OpenBean（Alioun 分支版）

**用 Mac 转写 soundcore Work（D3200）录音豆里的德英双语对话。**

OpenBean 是录音豆的开源 macOS App 和本地驱动。通过蓝牙和 Wi‑Fi 连接设备、解密录音，同步时自动转写。
这个分支版基于 [imraywang/openbean](https://github.com/imraywang/openbean)，App、驱动和协议文档都出自上游。
分支版在此之上支持了旧版固件，能转写德语和英语，可选用云端转写标出说话人，还能让 Claude Code 或 Codex 写摘要和日记。

[English](README.md) · [从源码编译](#从源码编译) · [更新日志（英文）](CHANGELOG.md) ·
[使用指南（英文）](docs/GUIDE.md) · [协议文档](docs/PROTOCOL.md) · [上游项目](https://github.com/imraywang/openbean)

> 分支版还没有发布安装包，也不会自动更新，需要从源码编译。上游在 macOS 26/27、Apple 芯片、录音豆固件 04.82 上测试。
> 固件 03.5x / 03.6x 的绑定流程在一台 03.68 固件的录音豆上验证过。界面支持中文和英文。

## 为什么用这个分支版

- **录音豆是 03.5x 或 03.6x 固件。** 这类固件要求 Mac 先用绑定密钥认证，否则不给录音列表、也不传文件。
  用 `bin/openbean bind` 绑定一次，之后 App 和命令行工具每次连接都会自动认证。
- **你说德语和英语。** SenseVoice 现在自动识别语言，不再默认按中文转写。在 Mac 上装上可选的 Parakeet 模型后，
  同一条录音里德语、英语交替说也能转写。
- **想知道谁说了什么。** 你可以选择让每条新录音经你的 Codex 命令行交给 GPT-6.3 Astra 转写，
  转写稿会标出说话人、声音和语气变化。
- **你已经在用 Claude Code 或 Codex。** OpenBean 可以为每次摘要和日记在后台跑一次这两个命令行，不用一直开着服务。
- **想让 agent 不只是读。** 你允许的话，agent 可以经 MCP 写摘要、开始同步，还能写心力模式的日记。

![Astra 转写示例，标有说话人，方括号里是声音和语气](docs/images/astra-transcript.png)

## 和上游对比

这里的上游指 [imraywang/openbean](https://github.com/imraywang/openbean) master 分支的
[`6f56b89`](https://github.com/imraywang/openbean/commit/6f56b8941c5ea57ce69bd9a1565b020ad2697d5c)，分支版从这个提交分出。
除非另有说明，下表比较的是 Mac 版。

| | 上游 `6f56b89` | 分支版 |
|---|---|---|
| 安装 | 0.5.0 的已签名、已公证 DMG，自动更新 | 只能从源码编译，不自动更新 |
| 心力模式、语音输入、录音、iPhone 预览版 | 有 | 同上游 |
| 认出我的声音、日记要点、干净的录音稿 | 有，在 0.5.0 之后的 master 上 | 同上游 |
| 固件 04.82 | 支持 | 支持 |
| 固件 03.5x / 03.6x | 不支持 | 绑定密钥认证，来自 Verky Yi 给上游提的 [PR #3](https://github.com/imraywang/openbean/pull/3)（上游尚未合并） |
| 本机转写语言 | SenseVoice，语言固定为中文 | SenseVoice 自动识别语言。可选 Parakeet 转写德语和英语 |
| 云端转写 | 没有，音频不离开 Mac | 可选为新录音启用 Astra，也可以用 Astra、Deepgram EU 或 OpenAI API 转写一条或多条录音 |
| 说话人 | 打开「认出我的声音」后标出你自己 | 另有 Astra 给出的说话人 A、说话人 B，以及声音和语气 |
| 摘要和日记 | OpenAI 兼容的大模型服务 | 另可用 Claude Code 或 Codex，或经 MCP 的 agent |
| MCP 服务 | 列出、读取、搜索录音 | 你允许的话，还能写摘要、开始同步、处理日记的大模型请求 |
| 导航 | 设置分散在几个页面，没有程序坞图标 | 一个设置页、五个分类。主窗口打开时有程序坞图标和菜单 |

分支版删除录音的唯一副本前会先问你，出错时会说清楚哪一步失败。在 03.5x / 03.6x 固件上，录音豆拒绝给列表时，
App 不会再丢掉还没下载的录音。完整改动见 [CHANGELOG.md](CHANGELOG.md)。

## 能做什么

| | |
|---|---|
| **心力模式** | 整天戴着录音豆，放回充电盒、靠近 Mac 后自动同步、转写、切成一段段对话，写出当天的日记和待办 |
| **语音输入** | 按录音豆的按键或快捷键说话，文字打进任意 App 的光标处，录音进行中也能用 |
| **录音** | 蓝牙自动同步（可续传）或 Wi‑Fi 快速下载，转写、点句播放、搜索、重点标记、摘要，每条录音可写成一份 Markdown 笔记（例如放进 Obsidian） |
| **给 agent 用** | MCP 服务，让你自己的 agent（Claude Code、Codex、Claude Desktop、Cursor 等）列出、读取、搜索录音。你允许的话，还能写摘要、开始同步 |
| **设备层** | Swift 库和命令行工具：扫描、设备信息、列表、下载、解密、实时音频、按键事件，以及 03.5x / 03.6x 固件的密钥绑定 |

App 不会对录音豆做绑定、解绑、恢复出厂或固件升级。只有命令行工具会绑定，而且只绑定还没绑定的录音豆，
见[固件 03.5x 和 03.6x](#固件-035x-和-036x)。心力模式可以在同步并核对本机副本后清理录音豆上的录音。
语音输入可以直接删除它自己创建的文件，不会先下载。清理遗留的语音输入文件前请看清提示。

## 从源码编译

需要 Apple 芯片的 Mac、macOS 26 及以上、Xcode 26 及以上和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。设置时会下载约 240 MB 的语音模型。可选的 Parakeet 还需下载 488 MB。

```bash
git clone https://github.com/Alioun/openbean.git && cd openbean
bin/build-app && open ".build/OpenBean Dev.app"
```

首次编译会下载 sherpa-onnx 和正式版的模型。OpenBean Dev 有单独的模型目录。
首次启动的设置向导会连接录音豆、下载语音模型并申请权限：**蓝牙**，以及往其他 App 打字需要的**辅助功能**。
要更新，退出 App，拉取 `master` 后重新运行 `bin/build-app`。如需保留权限，请参考[本机签名说明](docs/DEVELOPMENT.md)。

`bin/build-app` 编出来的是 **OpenBean Dev**，和上游发布的 OpenBean 是两个 App：

- 数据在 `~/Library/Application Support/openbean-dev`，所以录音库从空的开始。
- 它有自己的 bundle id `dev.openbean.app.dev`，macOS 会重新申请权限。
- 它的 MCP 服务注册名是 `openbean-dev`。「设置 → AI 和 agent → 给 agent 用（MCP）」里有适合你这个版本的命令。
- 给它装 Parakeet 要用 `Scripts/install-parakeet.sh --dev`。
- 它从不检查更新。

不要和别的 OpenBean 同时运行，否则两个都会去连录音豆。`OPENBEAN_FLAVOR=release bin/build-app` 编出的 App
和正式版用同一个身份和数据目录。在分支版配置自己的签名公钥之前，更新功能保持关闭。

iPhone 版：`bin/build-ios` 编模拟器版（不需要证书，加启动参数 `-demo YES` 用演示数据），`bin/build-ios device` 编真机版。
编真机版之前，先把 `App/project.yml` 里 `OpenBeanMobile` 的开发者团队和 bundle id 换成你自己的。
命令行工具、Swift 库、演示版和发版流程见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

## 固件 03.5x 和 03.6x

固件 04.82 不需要这一步。03.5x 和 03.6x 固件要先把录音豆绑到你的 Mac 上，只做一次：

1. **解绑前请先备份所有录音。测试时，解绑清空了录音豆上的所有录音。**
   如果录音豆还绑在 soundcore App 上，确认备份完整后再点 **Unlink**。
2. 退出 OpenBean，运行 `bin/openbean bind`，看到提示后按一下充电盒按钮。
3. 打开 OpenBean。之后每次连接它都会用保存的密钥自动认证。

密钥保存在 `~/Library/Application Support/openbean/d3200-auth.json`，只有你本人可读，OpenBean 和 OpenBean Dev 共用。
以后再绑回 soundcore App，这把密钥就作废。协议细节见[绑定密钥认证](docs/PROTOCOL.md#8a-binding-key-authentication-firmware-035x--036x-)。

## 使用

OpenBean 常驻菜单栏。左键点豆子图标打开主窗口，右键出菜单。主窗口打开时，OpenBean 也会出现在程序坞里，并有自己的菜单。
窗口默认打开「录音」。打开心力模式后，默认打开今天的心力模式页面。侧栏有这些页面：

- **心力模式**：走完一段简短的介绍后才会打开。开着时页面显示今天：同步进度、日记、待办和当天的对话。
  默认同步后从录音豆删除录音、本机音频保留 7 天，两项都可以自己选。转写一直保留。
- **录音**：列表和详情并排，播放、点句跳转、搜索、摘要、导出。录音豆上已经没有这条录音时，
  本机副本就是唯一一份，删除前会先问你。
- **语音输入**：说过的内容。齿轮按钮打开它的设置：快捷键（默认 ⌥ Space）、停顿、润色和个人词表。
- **录音豆**：电量、存储、固件，用来录会议和笔记的「开始录音」，以及删除录音豆上从未下载的语音输入文件的按钮。
- **设置**（⌘,）：所有设置，分五类：通用、录音豆、心力模式、语音输入、AI 和 agent。

快捷键见[使用指南](docs/GUIDE.md#the-main-window)。

## 转写

除非你选了 Astra，新录音都在本机转写。语音输入始终在本机进行：Apple 设备端听写做实时预览，SenseVoice-Small 定稿。

![OpenBean 通用设置里的「录音」一节：下载后自动转写的开关和录音转写模型的选择](docs/images/recording-settings.png)

- **本机。** SenseVoice 能识别普通话、粤语、英语、日语和韩语。同一条录音里说德语和英语，
  在 OpenBean Dev 里用 `Scripts/install-parakeet.sh --dev` [安装 Parakeet](docs/GUIDE.md#recording-languages)。装好后，本机的录音转写全部改用
  Parakeet，语音输入仍用 SenseVoice。录音里说中文、日语或韩语的话，不要装 Parakeet。
- **新录音都交给 GPT-6.3 Astra（经 Codex）。** 默认关闭。在「设置 → 通用 → 录音」里打开「下载后自动转写」，
  选择「通过 Codex 使用 GPT-6.3 Astra」，再确认你的 Codex 服务商。
  自动上传前，OpenBean 会核对账号和服务商。如果 Codex 使用支持的[本机网关](docs/GUIDE.md#cloud-transcription)，
  也可以选「同步时信任此网关」。OpenBean 会核对服务商和地址，但无法检测网关背后的账号变更。
  Astra 估计说话人何时切换和每句的时间。一条录音里的「说话人 A」到了另一条录音里可能是别人。
  改回「本机」就停止自动上传。
- **选几条录音交给云端。** 选中一条或多条录音，点「云端转写…」。要转写「未转写」列表里所有符合条件的录音，点「全部云端转写…」。
  整批只需确认一次。OpenBean 自动保存新转写稿。已有转写稿时，先对比再决定是否替换。
  在「窗口 → 云端转写队列」里可以查看进度或重新打开预览。

上传音频之前，请先确认这几点：

- **听写内容**：上传的录音包括心力模式期间录音豆录进去的听写。实时语音输入在本机处理音频。开启大模型润色后，听写文字会发给你选的服务。
  摘要、日记和录音笔记会跳过记录在案的心力模式听写。
- **费用**：Astra 用你的 Codex 套餐或服务商的价格。Deepgram 和 OpenAI API 各需一个 API 密钥，你可以选择把密钥存进钥匙串。
  OpenAI API 的费用和 ChatGPT 订阅分开计算。如果没收到转写结果，OpenBean 会重试一次。
  Deepgram 会再次收到整条录音，其他服务商只会收到未完成的片段。服务商可能会收费两次。
- **数据保留**：OpenAI API 的零数据保留不适用于 Codex 订阅，服务商可能保留音频和文字。
  Deepgram EU 返回结果后会丢弃音频和转写，只保留请求的元数据。

各服务商的条款和链接见使用指南的[云端转写](docs/GUIDE.md#cloud-transcription)一节。

## 摘要、日记和 agent

摘要和日记是可选的。在「设置 → AI 和 agent → 自动摘要与日记」里选谁来写：

- **大模型服务**：本机的 OpenAI 兼容服务（llama.cpp、Ollama、LM Studio），或云端服务。服务会收到转写文字。
  如果开启语音输入的大模型润色，也会用这项服务。
- **Claude Code 或 Codex**：OpenBean 每个请求经你的登录 shell 跑一次 `claude -p` 或 `codex exec`，
  不给它能跑命令、读文件或上网的工具。转写会用你的账号和额度发给这个命令行背后的模型服务。
  详见[使用指南](docs/GUIDE.md#claude-code-or-codex-summaries-diary)。
- **经 MCP 的 agent（进阶）**：一直跑着的 agent（例如 T3 Code 的工作流）用服务自带的 `write_heart_diary` 提示词处理 OpenBean 的请求。

App 里自带 `openbean-mcp`。它不联网，不能删除录音也不能录音，只在 agent 启动它时运行。
「设置 → AI 和 agent → 给 agent 用（MCP）」里有适合你这个版本的命令。

它读到的内容会交给你连接的 agent 和背后的模型。心力模式的转写默认不给 agent 读，需要你自己打开。
打开「允许 agent 写摘要、开始同步」后，agent 才能调用 `save_summary` 和 `sync_recorder`。
同步使用你选的录音转写模型，所以选了 Astra 时，同步会上传新录音。详见[使用指南](docs/GUIDE.md#mcp-tools)。

## iPhone 版（预览）

录音库和心力模式也能在 iPhone（iOS 26）上用：蓝牙同步在后台继续，长录音可以走 Wi‑Fi，转写在手机上完成，
摘要和日记用 Apple 的端侧模型或你自己选的大模型服务。语音输入、MCP 服务、Parakeet、云端转写和 Claude Code、Codex
只有 Mac 版有。iPhone 和 Mac 的录音库目前各管各的。

还没有 App Store 或 TestFlight 版本，需要按上面的步骤从源码编译。目前只在一台 iPhone、固件 04.82 上测过。
录音豆同一时间只接受一个连接：iPhone 用的时候先退出 Mac 上的 OpenBean。要换回 Mac，把 iPhone 的蓝牙关掉，
只把 iPhone 上的 App 划掉不一定会放开连接。

## 已知限制

- 录音豆空闲一阵后，按下按键的第一秒左右收不到声音。
- 录音中做完语音输入后，App 会重连一次蓝牙（约 5 秒）让录音豆停止外发实时音频。
- 蓝牙同步大约是录音时长的一半。长录音可以改走 Wi‑Fi，期间 Mac 会断网约一分钟。
- 说话人：打开「认出我的声音」后能标出哪些句子是你（佩戴者）说的，但不区分其他人，不到一秒的短句常常不标。
  Astra 标的说话人是估计，只在同一条录音里有效。
- iPhone 版：普通模式下录的音也会按心力模式的录音处理。每次走 Wi‑Fi 都要你确认加入录音豆的网络。

## 致谢

OpenBean 由 [imraywang](https://github.com/imraywang) 编写：Mac App、iPhone App、驱动、MCP 服务和协议文档。
Verky Yi 在上游 [PR #3](https://github.com/imraywang/openbean/pull/3) 里实现了 03.5x / 03.6x 固件的绑定密钥认证。
协议工作的起点是 [tacshi/Soundcore](https://github.com/tacshi/Soundcore) 的社区笔记。

## 第三方组件

`Scripts/fetch-deps.sh` 会下载以下语音组件，本仓库不包含它们：

- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)：Apache-2.0。ONNX Runtime：MIT。
- [SenseVoice-Small](https://github.com/FunAudioLLM/SenseVoice)：[FunASR 模型许可](https://github.com/modelscope/FunASR?tab=readme-ov-file#license)。
- [Silero VAD](https://github.com/snakers4/silero-vad)：MIT。

`Scripts/install-parakeet.sh` 会下载 sherpa-onnx 转成 8 位 ONNX 的
[NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)，NVIDIA 以
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 许可发布其权重。App 内置 [Sparkle](https://sparkle-project.org) 用于更新。

## 声明

OpenBean 是独立项目，与 Anker Innovations 无关，未获其认可或赞助。「soundcore」「Anker」是其所有者的商标，
这里只用来说明支持哪款硬件。协议是为了让你使用自己的设备而整理的，固件升级随时可能让它失效。

## 许可

[Apache-2.0](LICENSE)，另见 [NOTICE](NOTICE)。
