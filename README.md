<div align="center">
  <img src="docs/screenshots/app-icon.png" width="84" alt="Dialin 图标" />
  <h1>Dialin</h1>
  <p>一个任务优先的 macOS 专注工具。写下要做的事，转动圆盘，开始专注。</p>
</div>

<p align="center">
  <img src="docs/screenshots/focus-light.png" width="760" alt="Dialin 主界面，左侧显示任务与队列，右侧显示计时圆盘" />
</p>

## 快速开始

Apple 芯片 Mac 可下载 DMG 安装包。[GitHub Releases](https://github.com/ChrisEvans2/focus-on/releases)

从源码构建需要 macOS 13+、Swift Command Line Tools，以及 Node.js 20.19+（20.x）或 22.12+。

```sh
npm ci
npm run mac:build   # build/Dialin.app
npm run mac:open
```

从旧版切换时，先退出旧版应用，再打开 `Dialin.app`。

- `npm run mac:dev` 编译并启动独立的 `build/dev/Dialin Dev.app`，日志输出到终端。
- `npm run mac:dmg` 生成本地签名的 `build/Dialin-<版本>-<架构>.dmg` 测试包。
- `npm run dev` 在浏览器中体验任务、子任务、本地场景、计时和任务历史。

## 当前进度

已实现本机记录与回放（阶段 0），以及无需摄像头的桌面信号、任务画像、宠物提醒、反馈和专注复盘（1A–1D）。无任务会话推断、个人阈值和复盘中的离座识别仍在后续计划中。[更新日志](Changelog.md) · [监测开发计划](docs/attention-monitoring-plan.md)

- **任务与计时**。回车把任务加入队列，点「开始任务」直接开始。可添加和勾选手写子任务。圆盘设置含休息的总时长，满 35 分钟自动拆段，例如 55 分钟会分为 25 分钟专注、5 分钟休息、25 分钟专注。
- **菜单栏**。最小化后在后台继续计时。悬停可查看当前任务、轮次和剩余时间，也可以直接暂停、继续或完成任务。休息和结束时有宠物阶段提醒。
- **历史**。从顶栏打开历史，按七日图表切换日期，点击时长查看单轮详情、应用停留时间和实际提醒。计时到点会累计时长，任务可留待下一轮继续。[详细交互](docs/interaction.md)

## 桌面信号与任务画像

macOS 版在专注期间逐秒记录前台 App 和切换次数。「设置 → 桌面信号」可分别开启键鼠活动计数、窗口标题和 Safari / Chrome 域名。键鼠只记录活动次数与间隔。窗口标题需辅助功能权限，域名需浏览器自动化权限。暂停、休息或结束时停止采集。

任务画像在后台分析「这项任务可能用到哪些场景」。例如「学 RAG」可包含看课、读文档和写代码。你可以排除或手选场景，修改立即用于本轮，并在同名任务中沿用。缺少模型配置或推断失败时使用本地规则，低置信度时使用全局提醒规则。[画像评测](docs/evaluation/README.md)

### 桌面提醒规则

默认记录候选提醒。在「设置 → 桌面信号 → 桌面提醒规则」开启「桌面宠物提醒」后，从下一专注段起改用桌面规则展示分神提醒。可配置允许与限制名单和触发阈值。持续受限活动或频繁切换可触发强提醒，轻度分神按权重累计，达到 60 秒时宠物短暂眯眼。[规则细节](docs/attention-monitoring-plan.md#阶段-1--完成无需摄像头的首版)

### 提醒反馈与专注复盘

桌面强提醒提供「回去专注」和「我在专注」，点选后收起提醒并继续计时。休息、计时结束或手动完成正在计时的任务后，点「查看专注复盘」可查看本段时间线与加权预算，给片段补标或跳过。片段反馈保存在本机，以首次确认结果为准。

<p align="center">
  <img src="docs/screenshots/recap.png" width="520" alt="Dialin 专注复盘示例，显示时间线、实际时长、加权预算和片段反馈" />
</p>

## 摄像头与模型配置

- **本地摄像头提醒**使用 AVFoundation 与 Vision，在本机根据头部姿态和近似视线判断持续偏离。图像只在内存中处理。可在「设置 → 专注提醒」独立启停。
- **AI 摄像头识别**默认关闭。启用后需单独授权目标端点，应用会发送当前任务与抽样图片，传输时在主窗口和菜单栏显示目标主机。暂停、休息、结束或撤销授权会停止传输。可在「监测诊断」查看判断与耗时。[实机验收清单](docs/semantic-camera-validation.md)
- **文本模型**用于任务画像和增强档的标题分类。已配置端点时，本地档可发送任务名，标准与增强档还可发送手写子任务名，增强档可按设置发送任务主题及获准的窗口标题。

参照示例填写 `API_KEY`、`API_BASE_URL` 和 `MODEL`，可用独立的 `text` 段指定兼容文本接口。将文件保存为仓库根目录的 `config.yaml`，独立安装时也可放到 `~/Library/Application Support/Focus On/config.yaml`。环境变量 `FOCUS_ON_CONFIG` 可优先指定配置文件。[配置示例](config.example.yaml)

## 本机记录与离线回放

任务和计时状态保存在本机 WebKit 存储，原生采样、活动片段和反馈存入 SQLite，明细保留 30 天。采样缺口显示为「未识别时段」。Dialin 沿用原有的本机记录和配置位置。

完成一轮专注后，在仓库根目录用回放工具查看记录。

```sh
npm run replay -- list
npm run replay -- replay '<轮次ID>' --features
npm run replay -- label '<轮次ID>' '<片段ID>' focused
```

开发版在子命令前加 `--dev`，测试库可用 `--db <文件路径>`。回放会比较现场与离线判定（`matchesLive`），并列出实际提醒和加权预算。`--features` 展示逐秒信号及生效的任务画像，标签可选 `focused` 或 `distracted`。

## 技术与验证

React 19 与 TypeScript 负责界面，Vite 将前端打包进原生 WKWebView。SwiftPM 管理采集、计时、规则、推断与存储模块，回放复用同一套规则。模型请求由原生 URLSession 发出，Yams 读取本机配置。[Swift 模块](macos/Package.swift) · [npm 命令](package.json)

```sh
npm test                  # Playwright，需要 Google Chrome
npm run test:native       # Swift 计时与检测规则
npm run test:scenes       # 桌面信号与任务画像
npm run test:recording    # 记录、复盘和离线回放
npm run test:semantic     # AI 摄像头链路的离线验证
npm run test:mac          # 对已构建的 macOS App 运行原生冒烟
```

[macOS 实现与打包](docs/macos-mvp.md) · [实时视线调试](docs/gaze-debug.md) · [实验性眼动测试](docs/eye-test.md)

## 许可证

Dialin 源代码采用 MIT 许可证。[许可证正文](LICENSE)
