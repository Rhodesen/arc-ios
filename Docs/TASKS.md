# 任务登记

状态取 TODO、IN_PROGRESS、BLOCKED、TESTING、REVIEW、DONE。编号永久唯一，后续阶段获批后拆分。

编号 | 状态 | 任务及验收标准
---|---|---
P00-01 | DONE | 检查工作区、身份、工具和网络，记录限制
P00-02 | DONE | 独立 main 仓库，16 个文件齐全，无产品代码
P00-03 | DONE | 核实 arc-ios 保持公开，备份并替换旧文件，配置 origin，推送后核对远程 main 与本地哈希
P00-04 | DONE | 检查文档、忽略规则与提交，用户授权 P01，验收通过
P01-01 | DONE | 对每种候选路径登记前置条件、远程需求和来源，未知项明确标注
P01-02 | DONE | 对两项上游记录固定版本、许可、技术边界和未解问题
P01-03 | DONE | 给出路径判定表和真机正反例，逐条列出预期结果及停止条件
P01-04 | DONE | USER_ACCEPTED
P01-05 | DONE | 已验证公开同步及历史身份脱敏
P02-A | DONE | 通用选择、匿名类型检查、并发取消和脱敏单测通过，Linux 验证
P02-B | REVIEW | BUILD_PASSED，未签名 IPA 已上传，界面运行待手机确认
P02-C | TESTING | D2 发送前 EOF，等待真实协议响应
P03-A | IN_PROGRESS | 与 P02-C 联合验收，文件识别与保存待真机，身份与只读服务未验证
P03-A-IMPORT | BLOCKED | D9 真机导入失败。仅合成单文件条件通过，见 Research/IMPORT_AUDIT.md。冻结其他开发。
