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
P02-A | DONE | UNIT_TEST_PASSED / USER_ACCEPTED，基础逻辑与脱敏
P02-B | DONE | DEVICE_VERIFIED / USER_ACCEPTED，D13 诊断应用
P02-C | DONE | DEVICE_VERIFIED / USER_ACCEPTED，Surge 与 LocalDevVPN、切换及重启
P03-A | DONE | DEVICE_VERIFIED / USER_ACCEPTED，已有凭据自动复用、本机自配对、认证与只读服务
P03-A-IMPORT | DONE | DEVICE_VERIFIED / USER_ACCEPTED，导入无闪退、重启状态正确；选择器自动化超时另记
P04-A | BLOCKED | 官方资源预检已通过。待核实库使用与分发许可、免费签名和 iOS 27.0.1 本地生成。认证方案未定型
P04-B | TODO | A 通过后才验证登录、双重认证与会话恢复
P04-C | TODO | B 通过后验证团队和开发者服务只读请求
P04-D | TODO | 隐私、安全、重启、网络异常与真机验收

### 独立 UI 线

编号 | 状态 | 验收
---|---|---
D00-01 | REVIEW | Concept 03 文字约束已登记，原图一致性待核
D01-01 | REVIEW | 上版拒收。当前以模拟器真实空态、独立测试布局及明暗截图送审，待用户确认
D02-01 | IN_PROGRESS | 统一 DesignSystem，复核动态字体、无障碍、导航与设备状态桥接
