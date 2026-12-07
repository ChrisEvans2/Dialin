<div align="center">
  <img src="docs/screenshots/app-icon.png" width="120" alt="Focus On 图标" />
  <h1>Focus On · 专注时刻</h1>
  <p><strong>一个安静的 macOS 专注工具：写下要做的事，转动圆盘，剩下的交给它。</strong></p>
  <p>
    <img src="https://img.shields.io/badge/platform-macOS%2013%2B-597e6f" alt="platform" />
    <img src="https://img.shields.io/badge/%E5%89%8D%E7%AB%AF-React%2019%20%2B%20TypeScript-597e6f" alt="frontend" />
    <img src="https://img.shields.io/badge/%E5%8E%9F%E7%94%9F-Swift%20%2B%20Vision-597e6f" alt="native" />
    <img src="https://img.shields.io/badge/license-ISC-94aa99" alt="license" />
  </p>
</div>

<p align="center">
  <img src="docs/screenshots/hero-macos.png" width="760" alt="Focus On 主界面" />
</p>

## 为什么是 Focus On

大多数番茄钟让你先学一套规则。Focus On 只做一件事：**把“接下来要做什么”放在屏幕正中央**，然后用一个可以上手转动的圆盘陪你把时间走完。任务优先、计时其次，没有账号、没有同步、没有统计焦虑——所有数据只存在这台 Mac 上。

- **任务优先**：输入任务、按下开始，时钟自动让位缩到一侧，当前任务始终是主角。
- **圆盘即时钟**：像拧计时器一样拖动圆点设定总时长；满 35 分钟自动拆成“专注 + 5 分钟休息”的节奏，每段专注不超过 25 分钟。
- **分段记录每一次投入**：计时结束但事情还没做完？专注时长照样记进任务。最终完成时，历史里能看到这件事在什么时候、专注了多久。
- **轻提醒，不打断**：进入休息、专注完成时，一只圆角小团子从屏幕边缘探出头来，笑一笑就走——不抢焦点，鼠标可以穿过它。

## 界面

<table>
  <tr>
    <td><img src="docs/screenshots/focus-light.png" alt="浅色主题 · 专注" /></td>
    <td><img src="docs/screenshots/focus-dark.png" alt="深色主题 · 专注" /></td>
  </tr>
  <tr>
    <td align="center"><sub>浅色 · 灰绿的专注</sub></td>
    <td align="center"><sub>深色 · 荧光黄绿的专注</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/break-light.png" alt="休息倒计时" /></td>
    <td><img src="docs/screenshots/history.png" alt="历史任务" /></td>
  </tr>
  <tr>
    <td align="center"><sub>休息有自己的颜色，也可以一键跳过</sub></td>
    <td align="center"><sub>点七日柱状图选日期，点时长查看每轮专注</sub></td>
  </tr>
</table>

## 常驻菜单栏

主窗口可以随时最小化到菜单栏，计时在后台继续。悬停菜单栏图标即展开紧凑面板：当前任务、第几轮、剩余时间一目了然，抬手就能暂停或继续——不用切回窗口，思路不断。

<p align="center">
  <img src="docs/screenshots/menu-bar-popover.png" width="340" alt="菜单栏悬浮面板" />
</p>

## 分神了？宠物轻轻提醒你

开启摄像头专注提醒后，Focus On 在本机用头部姿态与近似视线判断你是否持续偏离屏幕。偏离几秒后，小团子探出头来看着你；回看屏幕，它便悄悄退下。进入休息或完成专注时，它也会斜着探出来报信：

<p align="center">
  <img src="docs/screenshots/phase-pet.png" alt="阶段提醒宠物" />
</p>

**默认本地处理**：不开启 AI 时，画面不上传、不保存；暂停、休息或结束计时，摄像头关闭。拒绝摄像头权限也不影响计时。

可在设置中单独开启 **AI 摄像头识别**：应用把当前任务、最近 2–4 张抽样图片，以及最多3次、15秒内的近期判断发送到配置的视觉模型接口，推断“可能专注／可能分神／离席／不确定”。画面变化触发采样，并且每 2 秒保底取帧；同一时间只有一个请求，旧画面不会无限排队。模型分别给出可见行为、与任务的关系及注意力推断依据：任务需要回复消息时，手机操作可以与任务一致；读写也不会自动被视为专注。明确且与任务无关的分神推断持续至少7秒后可提醒；不确定、低置信和断流时段不累计。摄像头看不到电脑屏幕内容，实际准确率和延迟需要实机验证，推断不是已知的心理事实。

配置步骤：

1. 参照 [config.example.yaml](config.example.yaml)，在项目根目录的 `config.yaml` 中填写 `API_KEY`、`API_BASE_URL`；默认模型为支持图片的 `deepseek-flash`。URL 可以是服务根地址、`/v1` 或完整 `/chat/completions` 地址。
2. 重新构建并打开 macOS 应用，在设置中开启“AI 摄像头识别”后开始任务。只调试 AI 时，可以关闭“摄像头专注提醒”。
3. 在“监测诊断”查看最近的 AI 注意力推断、可见行为、推断依据、耗时与有效持续时间。未填写具体任务时使用“电脑前工作或学习”的默认基准；正常连续朝向可以给出中等把握的专注倾向，画面真正不足时仍允许不确定。只有高置信、任务无关的持续分神推断才累计 AI 提醒。修改配置后点击“重新读取 AI 配置”。

从 Finder 打开本地构建的应用也能读取本项目的配置。独立安装时可放到 `~/Library/Application Support/Focus On/config.yaml`；命令行可用 `FOCUS_ON_CONFIG` 指定配置文件，优先级最高。配置文件不会被打包或传给网页；本地仅短时保留图片内存，AI 模式会上传抽样画面到指定的接口，服务端处理规则由接口提供方决定。网络错误、过期和不合格的 AI 结果会显示在监测诊断中。暂停或休息会取消请求。

实机场景清单见 [AI 摄像头验收](docs/semantic-camera-validation.md)。

## 安装

**下载 DMG**：前往 [Releases](https://github.com/ChrisEvans2/focus-on/releases) 获取最新打包（Apple 芯片）。当前为本地签名测试包，未经过 Apple 公证，首次打开如被拦截，请在 系统设置 → 隐私与安全性 中选择“仍要打开”。

**从源码构建**（需要 macOS 13+ 与 Swift Command Line Tools，不需要完整 Xcode）：

实际摄像头与 AI 链路的开发测试可直接运行 `npm run mac:dev`。它使用 Debug 编译和独立的开发版 App 身份，不生成 DMG；运行日志显示在终端，修改代码后重新执行。开发版首次使用需要允许摄像头，并在设置中开启“AI 摄像头识别”。

```sh
npm install
npm run mac:build   # 产出 build/Focus On.app
npm run mac:open
```

也可以一行命令打出自己的 DMG：`npm run mac:dmg`。

**只想在浏览器里试试**：`npm install && npm run dev`，打开终端显示的本地地址即可使用任务与计时功能（摄像头提醒为 macOS 应用专属）。

## 桌面信号与任务画像

在 macOS 应用的「设置 → 桌面信号与任务画像」中可分别开启键鼠活动、窗口标题和浏览器域名。默认只记录前台 App 和切换次数。键鼠采集只统计按下、点击、滚动次数及间隔。窗口标题通过辅助功能读取，域名只在 Safari / Chrome 位于前台时按需申请自动化权限。权限缺失时继续记录可用来源，回放优先显示标题，其次是域名和 App。每次暂停、休息或结束都会停止采集。[Apple 焦点窗口属性](https://developer.apple.com/documentation/applicationservices/kaxfocusedwindowattribute)

输入任务后按回车加入队列，也可以直接点「开始任务」。文本模型会在后台分析可能的使用场景。例如「学 RAG」可能涉及看课、读文档和写代码。候选自动显示，计时可以立即开始。模型把握较低时仍会显示候选，监测使用全局规则。模型不可用时使用本地规则。

点场景旁的叉可排除该场景，也可以通过「调整场景（可选）」指定一个场景。修正立即用于本轮，同名任务沿用这项偏好。清空手选场景后使用全局规则。点「恢复自动分析」可重新获取候选，先前排除的场景会继续隐藏。

「子任务」用来添加和勾选自己写的事项。名称为整项任务补充上下文，勾选只更新完成情况。历史和回放沿用同一项任务和计时轮次。浏览器版提供相同的手写清单、本地场景和手动纠正。

文本模型沿用原生 YAML 配置，也可配置独立的 `text` 段。标准和增强档发送任务名与手写子任务名，本地档只可发送任务名，子任务名在本机处理。关闭文本端点可全程使用本地规则。云端摄像头画面单独按端点授权。传输期间主窗口和菜单栏显示目标主机，撤销或切到本地档立即取消上传。[配置示例](config.example.yaml) · [画像评测与复验](docs/evaluation/README.md)

打包后可运行 `"build/Focus On.app/Contents/MacOS/FocusOn" --smoke-test "$(mktemp -d)" --scenes-only`。专项使用隔离数据库和替身模型，验证任务卡、同轮纠正、名单设置、实际宠物表情与强提醒，以及原生回放。

### 桌面提醒规则

macOS 默认记录桌面规则的候选提醒。要试用宠物，在「设置 → 桌面提醒规则」开启「桌面宠物提醒」。策略和阈值从下一专注段生效，每段只由一种策略展示提醒。手工保存的允许／限制名单从下一次采样生效，支持应用 bundle ID、域名及其子域。更具体的域名优先于上级域名和应用，同一条目同时出现在两份名单时采用限制。

- 默认受限站点为 YouTube、哔哩哔哩、抖音和 TikTok。高置信画像可以放行任一候选场景。增强档开启窗口标题后，已判与主题相关的课程可以安心观看，同站已判无关且娱乐的标题可触发强提醒。等待结果期间使用当时的画像和本地名单。手工名单命中、敏感应用及低置信画像均跳过标题请求。浏览器配置了名单时，只有与焦点窗口相符、且来自提供域名的同一标签页的标题可以发送。
- 持续受限默认 30 秒触发强提醒，可调至 15–30 秒。另一触发条件是两分钟内在灰名单或受限活动之间切换，默认 4 次，可调至 2–20 次。回到允许活动后宠物收起。纯纸笔画像允许旧网页留在前台。未允许应用有键鼠输入才累计停留，每次输入后最多延续 3 秒。
- 灰名单站点 Reddit、X 和微博按每秒 0.5 秒计入预算，标题明确无关但未判为娱乐的弱片段按每秒 1 秒计。每满 60 秒，角落宠物短暂眯眼一次。强提醒和采样缺口均不计入预算。暂停保留已积累的额度，下一专注段重新累计。

### 提醒反馈与专注复盘

桌面强提醒出现时，可以点「回去专注」确认分神，或点「我在专注」标记误报。两种选择都会收起本次提醒，计时继续。宠物本身可点击穿透，只有气泡操作区接收点击。

休息时、计时结束后，或手动完成正在计时的任务后，点「查看专注复盘」可查看本段时间线，区分实际时长和加权预算。可确认建议片段，也可展开全部片段补标。反馈按片段保存在本机。同一片段以首次确认的结果为准，跳过复盘不提交反馈。时间线预留「离开」，真实离座判定在阶段 3 接入。

## 本机记录与离线回放

macOS 版在运行中的专注阶段每秒记录前台应用的 bundle ID。摄像头和 AI 均可关闭，离座时计时继续。已开启的视觉来源只把可用的头姿数值、在席状态和分类结果写入记录。逐秒样本、片段和手动标签在本机保留 30 天。

点主页面「今日已完成」旁的三横线进入历史。上方点柱子切换每日专注统计，下方按「今天」「昨天」「前天」「更早些时间」列出全部已完成任务。点当天专注总时长或任务行的时长，可进入对应的单轮详情。当天有多轮时，可按开始时间切换，查看实际使用过的 App、各自的停留时长和提醒。缺少采样的时间标为「未识别时段」。左箭头回到原来选中的日期，上箭头直接回主页面。

用开发版完成一轮后，在仓库根目录运行以下命令。先从列表复制轮次 ID，再从回放结果复制片段 ID。

```sh
npm run replay -- --dev list
npm run replay -- --dev replay '轮次ID' --features
npm run replay -- --dev label '轮次ID' '片段ID' focused
```

正式版省略 `--dev`。也可用 `--db 文件路径` 指向测试库。输出中 `matchesLive` 表示回放与现场记录逐项一致，`proposedAtSecond` 是拟提醒时刻，`shownReminders` 是实际展示事件。暂停会打断连续证据，缺采样记作未知。标签可选 `focused` 或 `distracted`。

加上 `--features` 可读每秒生效的完整画像及 `sceneChanges` 画像变更记录。同一秒内的多次手动纠正按顺序保留。

桌面规则回放会显示加权总秒数 `budgetSeconds`。每次表情的 `budgetNotices` 列出触发秒数和贡献片段，`--features` 还可查看每秒已生效的标题判断及 30／60／120 秒窗口。加上 `--seconds 20 --switches 3` 可以离线比较其他阈值。旧轮次继续使用存档的规则版本，`--app com.apple.Safari --seconds 45` 可按旧版指定应用停留规则重算。旧版宠物试用入口仍为 `FOCUS_ON_WATCH_APP=com.apple.Safari FOCUS_ON_REMINDER_STRATEGY=dwell npm run mac:dev`。

运行 `npm run test:recording` 验证 25 / 5 / 25 分钟的加速记录与回放。在 macOS 上，`npm run mac:dev -- --smoke-test "$(mktemp -d)" --recording-only` 会打开打包应用，用临时数据库验证开始、最小化、暂停、继续和到点结算。

## 技术一瞥

React 19 + TypeScript 负责界面，Swift + AVFoundation + Vision 负责本机视觉检测，可选的 AI 模式通过原生 URLSession 直接调用模型 API，无需 Node 后台或 DSH。Yams 负责读取 YAML 配置。Playwright 覆盖计时、历史、主题与原生桥接；Swift 侧有独立检测规则与 AI 离线检查。

更深入的设计与实现细节：

- [交互与设计详解](docs/interaction.md) — 圆盘、队列、历史、主题等界面行为的完整说明
- [macOS MVP 文档](docs/macos-mvp.md) — 实现边界、实机验收与打包说明
- [实时视线调试](docs/gaze-debug.md) — 在真实画面上查看瞳孔与眼睑标记
- [眼动测试说明](docs/eye-test.md) — 实验性的视线采样工具
