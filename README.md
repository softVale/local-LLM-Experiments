# Local LLM Experiments | 本地模型实验笔记

一次关于 ScarletKc-2.0 在消费级 AMD 显卡上运行、记忆注入和 MCP 工具适配的个人实验。

实验日期：2026-12-01。模型：ScarletKc-2.0 IQ3_XXS；RX 7800 XT 16 GB；llama.cpp Vulkan。

## 实验记录

- [工具调用失效与适配](reports/tool-calling.md)
- [记忆注入对照](reports/memory-injection.md)
- [本地推理与量化](reports/inference.md)
- [三工具门面设计](reports/tool-facade.md)
- [对话风格：10 条固定 prompt 的定性记录](reports/conversation.md)
- [工具调用退化测试脚本（harness）](harness/README.md)

## 主要观察

- 短对话生成约 30–31.6 tok/s。
- 本地桩测试中，3/6/9/14 个工具的任务完成数分别为 5/5、5/5、4/5、2/5。
- 真实 MCP 测试中，五个原始工具完成 3/5，三工具门面完成 5/5。
- 四组有无记忆注入的对照中，注入组回答更贴合记录。

这些是单机、小样本观察，不是模型排名，也不能推广为所有模型的工具数量阈值。完成回答不等于答案完全正确。原始运行日志未公开。新增的 harness 使用模拟后端，可用于观察工具调用退化的迹象，但无法稳定复现真实后端的具体调用次数；不同工具档位同时改变数量与可用功能，并非严格单变量对照。暂不宣称原实验可独立复现。

纯聊天方面，补充了无系统提示、无历史的 10 条固定 prompt 单次采样记录与复现参数。部分输出偏自然闲聊，部分呈现通用助手或心理咨询式表达；两条出现简繁混用。以上为定性观察与个人评价，不是情感能力评分，也未验证这些现象与量化的因果关系。

感谢 ScarletKc-2.0 原作者及量化、llama.cpp 社区。本仓库仅记录第三方使用实验，不代表模型作者，不分发模型权重，也不承诺持续维护。

English summary: A small, single-machine experiment on local companion LLM inference, memory injection and MCP tool facade design. Findings are configuration-specific and preliminary.
