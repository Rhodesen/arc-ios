# P05 · 本地签名真机阻塞修复（TESTING，待真机验收）

已完成 P05 真机验收暴露的两个阻塞问题修复（保持 `d13-device-verified` 与 `p04-device-verified` 核心零修改，采用构建期增量桥接）：
1. **本机真实 UDID 识别（问题 A）**：新增 `Research/SigningLab/device.rs` 与 `DeviceAndImport.swift`，复用 D13 已验收的 RP + CDTunnel + RSD + 可信 Lockdown 链路读取 `UniqueDeviceID`（并与 RSD `Properties["UniqueDeviceID"]` 交叉核验），支持在 P05 面板内恢复/导入/自配对 RPPairing 记录及单次 Bonjour 回环端口发现。严格校验 UDID 格式（仅接受 40 位十六进制或 `8-16` 十六进制，拒绝 ECID、序列号、UUID/配对标识），不再强制宿主 `embedded.mobileprovision` 仅含单个设备，不从多设备列表中任意挑选，无法唯一确认时安全停止且不写入 Apple 账户。
2. **IPA 文件选择器与外部 URL 导入（问题 B）**：参考 SideStore 与 D10–D13 实测结论，将 IPA 选择器切换为 `com.apple.itunes.ipa` 专属 UTType + 复制模式（`asCopy: true`），在回调内立即获取安全作用域并 O(1) 暂存临时副本（仅清理可证明归本应用的临时副本，绝不删除外部原件）；新增 `SigningScene`、`CFBundleDocumentTypes`、`UTImportedTypeDeclarations` 与 `LSSupportsOpeningDocumentsInPlace`，支持从“文件”应用冷/热启动打开 `.ipa` 及配对文件；完善选择器实例令牌、滑动关闭检测与全路径错误反馈，禁止静默失败。

沿用 `org.example.arca.authlab` Bundle ID 与既有 P04/P05 钥匙串（构建号升至 3），无需卸载旧版或重新登录。[f6ae18d 构建通过](https://github.com/Rhodesen/arc-ios/actions/runs/49644955656)（Xcode 16.4 / iOS SDK 18.5，P04 18/18 + P05 portal 1/1、D13 RP 4/4 + UDID 3/3、D13 TransportKit 18/18、P05 主机单测与 zsign 回归全通），[未签名 IPA](https://github.com/Rhodesen/arc-ios/actions/runs/49644955656/artifacts/16930192662) 已下载独立复核。真实 Apple 开发证书申请、设备/App ID 注册、真机系统文件选择、真机 D13 获取 UDID 与真机签名仍为 UNVERIFIED，保持 TESTING 等待用户真机验收，禁止进入 P06。

**后续优化待办（不属于本轮范围）**：P04 冷启动自动执行 Mac 辅助服务、Apple 账户、开发者团队及权限查询耗时约 5 秒，后续需优化会话生命周期为本地状态优先、按需认证，避免无条件重复网络认证。

[此前 03113fb 构建通过](https://github.com/Rhodesen/arc-ios/actions/runs/49407025798)，内置 Probe 已在 Linux 使用临时密钥连签两次，详见 TEST_RESULTS。

P04 用户确认七项通过，测试包源码已推送标签 p04-device-verified（dd6733b）。Apple ID 登录、开发者授权、免费团队、三类资源读取、Keychain、重启和免密码重验均 DEVICE_VERIFIED / USER_ACCEPTED。未单独报告验证码或付费团队。D13 与 P04 核心保持冻结。

P05 独立测试包沿用原账户容器。首次使用自有 Probe，确认前只读，签名后检查再次预检时的资源复用。真实申请、注册和 Apple 描述文件、真机签名仍 UNVERIFIED。无真实账户材料参与开发或 CI。禁止进入 P06。

## 历史进度

D13 已验收冻结。官方 APK 获取、双库预检与模拟器离线复用通过。执行及组合分发许可待核实，免费真机生成与 Apple 服务接受均未验证，详见 [可行性记录](Research/LOCAL_ANISETTE.md)。P04-B 至 D 未启动。

上一版 9ebcc29 已拒收。73d0b0e 仅模拟器审图，浅深色与显式样例见 TEST_RESULTS。用户未验收。首页改为空态，头像为账户菜单，无下载器或模拟业务动作。设备适配读取 D13 同一查询定义，只读调用已做类型检查，模拟器不执行 RP。旧应用钥匙串不会因查询同名自动共享。正式目标仍需确认签名身份、接入 D13 设备构建及验证，不覆盖 D13。

认证未接通。见 SECURITY 的 isideload 缺省远程、错误链与授权门禁。下一步须先取得可用且许可明确的本地提供方与运行库，再实测 Apple 开发者授权。无第三方回退。

D2 四次均在发送前 EOF，L2。D3 新增本机记录管理，网络请求未变。未证实断连原因。待真机确认导入、重启、删除。身份及只读服务仍 UNVERIFIED。

D3 用户反馈点击导入无响应。D4 直接呈现文件选择器，待 PAIR-02a 真机验证。

D4 用户可选 IPA，点 plist 无反应。D5 改用系统属性列表筛选，取消对文件提供方大小元数据的依赖，真机待验。

D5 用户点选无响应。D6 使用默认展示，回调中主动关闭并反馈，待真机验证。

D6 模拟器复现单击后选择器停留。PAIR-02d 未通过，原因未定。不发布 IPA。

D7 按用户要求直接构建，不跑模拟器。改为复制导入，单击和返回结果仍待真机确认。

PAIR-02f 两轮均首次访问停留，后续启动 D7 可读合成文件。故障可发生在回调之前，文件提供器状态与时序待区分。未发布新包。

D8 仅导入。D7 真机选择无反应。改为显式勾选和打开，区分未回调和后续步骤。真机未验证。

D8 构建通过。PAIR-02g 系统选择 0/3，取消通过，回调后独立用例 5/5。真机未验，继续阻塞于系统回调前。

D9 应用 c3e9ae9，模拟器集成 14163e2，PAIR-02h 四个交互阶段均通过，真机目标构建已复检。P03-A-IMPORT 仅限导入，等待真机实际结果。多文件来源失效风险见 TEST_RESULTS，未验证认证或服务。

2026-12-14 [D9 源码审计](Research/IMPORT_AUDIT.md)。真机反馈导入失败，覆盖先前 REVIEW。未确定具体失败边界，未核验重签后的包。本轮只更新审计和任务状态，冻结其他开发，未构建。

D10 · P03-A-IMPORT REVIEW。应用 c745a8c，测试 bfed8f2，两个入口共用本机导入流程。多文件选择器 4/4，文件 App 打开方式 3/3，模拟器系统版本不同，见 TEST_RESULTS。iOS 27.0.1 重签后行为、真实云端提供器仍 UNVERIFIED。其他任务保持冻结。

D10 · d10-import-checkpoint（029c8bf）。用户确认共享导入、识别、写入和回读真机通过，未指定入口。冻结现有导入流程。旧探测七次发送前 EOF，停止该方向调试。
D11 · 恢复 P02-C / P03-A，仅测试已保存 RP 记录。下一步核验 iOS 27.0.1 + Surge 的 RP 端口、配对、隧道、RSD 和只读查询。见 Research/TRANSPORT.md。真机全链仍 UNVERIFIED。

D12 · P02-C / P03-A TESTING。用户反馈点击闪退，最新称 D10，先前紧接 D11，缺少设备崩溃报告。仅在 D11 等效主机路径复现有限栈崩溃。已换用 SideStore 同版本协议库，保持 D10 导入。按现有 Surge 与可用的 LocalDevVPN 路径分别验证回环、只读服务、稳定性；不覆盖已有记录，不要求切换代理。自配对单独验收。

D12 真机复开验收 · 03b7065，标签 d12-device-verified。用户确认重新打开后无需导入，已有配对验证、隧道、RSD、受信任服务与系统版本查询均通过。修正早先“凭据丢失”的判断。原始文件名没有持久化，D12 启动时导入栏固定显示等待操作。
D13 · 只更新界面状态及无效默认端口的自动发现。保留 D12 存储与设备协议。按品牌归属、不同配对方式与换网恢复分项留证。未进入 P04。
D13 应用 27c80f3 已构建复检。模拟器独立恢复检查 3/3，文件选择器自动化未整组通过，见 TEST_RESULTS。真机 D13 界面与代理路径待验证，等待反馈和 P04 单独批准。

D13 正式验收，d13-device-verified → 27c80f3。用户确认 Surge、LocalDevVPN、切换、重启恢复、配对与只读查询均通过，详见 TEST_RESULTS。冻结 TransportKit 及 TransportPrototype 含配对、隧道、RSD。批准 P04，先验证 P04-A，仅允许本地计算与必要 Apple 服务。

P04-A 扩展选型见 [调用链矩阵](Research/AUTH_OPTIONS.md)。SideInstaller 上游报告开发者令牌拒绝，未找到满足所有门禁的替代方案。维持实验隔离，未进入 P04-B。

9ebcc29 · D00–D02 已独立启动。D01 模拟 Library 与可选 Apple 静态资源校验包已构建，见 TEST_RESULTS。P04-A 真实认证仍 BLOCKED，见 SECURITY 的实验和分发边界。未接入 isideload，无账户输入。D13 保持冻结。
