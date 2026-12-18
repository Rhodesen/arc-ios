# 任务登记

状态取 TODO、IN_PROGRESS、BLOCKED、TESTING、REVIEW、DONE。编号永久唯一，后续阶段获批后拆分。

编号 | 状态 | 任务及验收标准
---|---|---
PHASE0A-01 | REVIEW | Phase 0A+：修订架构评审报告与 8 项纠偏，修正参考模型跨应用误删/错误 Verified/rc=17 阶段语义缺口，补齐 Python+Swift 1:1 同步 15 类反例，建立强制 macOS Swift/D13/冻结+补丁 P06 Rust CI 门禁与修订版 Phase 0B 方案。
PHASE0B-01 | TODO | Phase 0B（待批准）：写入结果结构化（逐 App/Profile + 5 态汇总）、同隧道写后回读、单应用隔离、未知结果禁盲重试、自续签末位保护、无归属证据默认保留旧 Profile、修复 patch_engine 根测试编译。
PHASE0C-01 | TODO | Phase 0C（待批准）：落地签名收据（receipt.v2.json）、四级身份可信度（Verified/Recorded/Unknown/Conflicted）与唯一 SigningPolicyGate。
PHASE0D-01 | TODO | Phase 0D（待批准）：修复后台自动续签断连绕过、快捷指令排除项、真实取消语义、配对导出异常清理、日志/锁屏脱敏及 T01–T08 真机回归验收。
L10N-01 | TESTING | 中文入口、标题、额度及续签提示统一使用应用标识符，保留英文原名。
SET-04 | TESTING | 设置首页 4＋4＋3，通用管理基础、网络、导入、存储与重置。覆盖旧存档及账户写入保护。
SET-03 | TESTING | 恢复隐私与安全性、诊断与日志原名和一级入口。验收配对管理、手动检测及真实自动续签记录。
SET-02 | TESTING | 应用偏好末尾进入关于，保留隐私说明、连接诊断和随包开源许可。
AUTO-UI-01 | TESTING | 总开关、续签时机、范围独立。验证每日自动化指引、高级限制、通知与最近 30 次记录。
PAIR-UI-01 | TESTING | 设备配对页仅在本次测试完成后显示结果，保留通过时间或失败原因与重试入口。
LIB-02 | TESTING | 覆盖升级后离线复用资源库图标，验证滚动复用不串图。
SET-01 | TESTING | 设置页滚动时合并通知，停止后仅更新变化行。
LIB-01 | TESTING | 资源库与 App IDs 使用相同的原生下拉事件，轻拉不请求，刷新中不重复震动。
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
P04-B | DONE | DEVICE_VERIFIED / USER_ACCEPTED · Apple ID 登录与开发者服务授权。双重认证单独分支未报告
P04-C | DONE | DEVICE_VERIFIED / USER_ACCEPTED · 免费团队及证书、App IDs、描述文件真实读取
P04-D | DONE | DEVICE_VERIFIED / USER_ACCEPTED · Keychain 持久化、重启及免密码会话重验。过期及异常分支另验
P05-A | TESTING | 证书列表、密钥及 CSR、私钥匹配与有效期、确认后申请、额度错误和防重复；长生命周期 PortalRuntime 会话复用与 P04 冷启动本地优先
P05-B | TESTING | 4 态 App ID 额度模型（含未知额度诚实展示与错误码 37 处理）、稳定映射、扩展类型精准识别、App Groups 独立映射、语义权限引擎与部分写入恢复
P05-C | TESTING | 桥接 D13 可信设备服务确认本机真实 UDID（绑定配对指纹持久化，区分缓存与在线态）、SigningMaterialProvider（Apple/本地证书离线/缓存零请求）与描述文件语义校验
P05-D | TESTING | IPA 单次解包与扩展原地移除、原生零拷贝代码页哈希校验、流式封包 SHA-256/CRC 校验、SignedAppBundle 输出与单页确认界面
P05-E | TESTING | 自有样例与多权限/多扩展 IPA 真机首签及重复签名，确认网络请求降幅、冷启动速度及资源复用。不得推断安装与运行

### 独立 UI 线（暂停，状态保留在暂停前节点）

编号 | 状态 | 验收
---|---|---
D00-01 | REVIEW | Concept 03 文字约束已登记，原图一致性待核
D01-01 | REVIEW | 上版拒收。当前以模拟器真实空态、独立测试布局及明暗截图送审，待用户确认
D02-01 | BLOCKED | 统一 DesignSystem，复核动态字体、无障碍、导航与设备状态桥接
