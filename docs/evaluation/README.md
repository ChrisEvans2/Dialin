# 任务场景画像评测

54 个公开活动改写的任务在本地规则与真实 DeepSeek 端点上各运行一次。「学 RAG」的模型原始回答给出看课、阅读文档、写代码、查资料与笔记四个候选，置信度为 0.6。应用会显示这些候选。置信度低于 0.65 时，监测使用全局规则，手动选定的场景优先。[逐条模型结果](deepseek-2026-12-04.json)

## 2026-12-04 结果

| 来源 | 场景覆盖率 | 多余场景比例 | 场景及屏幕类型均命中 | 预期低置信命中 | JSON 合规 | 延迟 P50 / P95 |
| --- | --- | --- | --- | --- | --- | --- |
| 本地规则 `scenario-rules-v3` | 47/74（63.5%） | 4/51（7.8%） | 37/74（50.0%） | 3/3 | 本机直接生成结构体 | 0.109 / 0.193 毫秒 |
| DeepSeek `deepseek-flash`，提示词 `task-scenarios-v2` | 64/74（86.5%） | 112/176（63.6%） | 61/74（82.4%） | 2/3 | 53/54（98.1%） | 1.047 / 1.396 秒 |
| 本机 Qwen | 待测 | 待测 | 待测 | 待测 | 待测 | 本机未安装 |

DeepSeek 的 54 次请求使用应用中的文本客户端和严格校验器依次执行，每项只发送公开任务名。第 15 项返回的数据未通过校验。结果包含所有 54 项和当次网络耗时。协议测试另覆盖本机免 Key 的 Ollama 与 LM Studio 配置。[DeepSeek 模型文档](https://api-docs.deepseek.com/quick_start/pricing/) · [Ollama 兼容接口](https://docs.ollama.com/api/openai-compatibility) · [LM Studio 结构化输出](https://lmstudio.ai/docs/developer/openai-compat/structured-output)

## 标注与计分

开发回归集含 37 个单场景、14 个双场景和 3 个三场景任务，共 74 个预期场景。独立代理看任务名、来源和标签词表填写了可接受场景和各自的使用表面，未查看模型回复。模型采集后用同一批回答按这份标注离线计分。逐条结果保留采集与计分两版数据指纹。个人真实任务和人工标注仍待验证。[样本与词表](scene-tasks.json)

- **覆盖率**为命中的标注场景数除以全部标注场景数。一个候选至多匹配一个标注。响应失败的任务保留在分母中。
- **多余场景比例**为未匹配标注的候选数除以全部返回候选数。用预设别名匹配场景名，重复覆盖同一标注或词表未识别的候选均计入。这个数字受标注范围和别名影响。
- **屏幕类型命中率**要求同一候选同时命中场景及其标注的屏幕、离屏或混合类型。匹配数相同时优先采用表面命中较多的配对。延迟按每项请求的端到端耗时取最近秩 P50/P95。

| 样本来源 | 活动 |
| --- | --- |
| cs50-psets / cs50-lectures | 使用公开编程作业和课程录像。 [CS50x 作业](https://cs50.harvard.edu/x/2025/psets/) · [课程录像](https://cs50.harvard.edu/x/2025/weeks/1/) |
| british-council-reading / british-council-writing | 将英语课程里的阅读与写作练习简写为待办事项。 [阅读练习](https://learnenglish.britishcouncil.org/free-resources/reading/b1) · [写作练习](https://learnenglish.britishcouncil.org/free-resources/writing/b1) |
| drawabox | 用纸笔完成线条、椭圆和透视练习。 [Drawabox 第一课](https://drawabox.com/lesson/1) |
| scrum-guide | 参加计划、站会、评审和回顾。 [Scrum Guide](https://scrumguides.org/scrum-guide.html) |
| focus-on / ambiguous | 项目已做过的开发任务和「学 RAG」一类有多种解释的事项。 [实施方案](../attention-monitoring-plan.md) |

## 复验

在仓库根目录执行。模型配置命令会向所选端点发送公开任务名，按其计费设置运行。离线重新计分只读取已有回答。

```sh
npm run eval:scenes -- docs/evaluation/scene-tasks.json --local-rules
npm run eval:scenes -- docs/evaluation/scene-tasks.json --rescore docs/evaluation/deepseek-2026-12-04.json
npm run eval:scenes -- docs/evaluation/scene-tasks.json --config /path/to/deepseek.yaml
npm run eval:scenes -- docs/evaluation/scene-tasks.json --config /path/to/qwen.yaml
```

自有评测集使用相同格式。提供 50–100 个不同的脱敏任务，每个 `expected` 项填写场景 `label` 和可接受的 `surfaces`，信息不足的任务可标记 `lowConfidence`。重新计分要求任务名和顺序与采集时完全相同。
