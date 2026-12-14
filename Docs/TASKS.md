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
P04-Z1 | REVIEW | [Zeus 与 SideStore](Research/ZEUS.md) 分开核实产品说明、源码、真实授权，已批准仅 Mac 辅助服务
P04-E1 | REVIEW | 隔离 isideload 认证子集，缺少提供方立即返回，TLS 与脱敏测试及 iPhone arm64 编译
P04-A | BLOCKED | 仅暂停 Android 候选，独立引擎可继续。待核实库使用与分发许可、免费签名和 iOS 27.0.1 本地生成。认证方案未定型
P04-B | TESTING | Mac V3、账户登录、按需双重验证。待 Apple 接受
P04-C | TESTING | 开发者令牌、免费团队及证书、App IDs、描述文件列表真机验证
P04-D | TESTING | 请求隔离、Keychain 绑定、重启和失效实测。需用户验收

### 独立 UI 线（暂停，状态保留在暂停前节点）

编号 | 状态 | 验收
---|---|---
D00-01 | REVIEW | Concept 03 文字约束已登记，原图一致性待核
D01-01 | REVIEW | 上版拒收。当前以模拟器真实空态、独立测试布局及明暗截图送审，待用户确认
D02-01 | BLOCKED | 统一 DesignSystem，复核动态字体、无障碍、导航与设备状态桥接
