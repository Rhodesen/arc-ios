# 决策记录

编号 | 状态 | 依据与影响
---|---|---
ADR-01 | 已确认 | P00 产品约束要求本地优先。引入任何远程需求须说明服务归属与必要性
ADR-02 | 已确认 | 用户要求纯代码 UIKit，设计线单独批准，业务能力按证据接入
ADR-03 | 提议 | 以协议替换外部服务便于离线测试。待 P08 用实际依赖图复核
ADR-04 | 待决 | 最低 iOS、通信实现、容器方案及许可证分别等待兼容性、设备和许可证据
ADR-05 | 已确认 | 永久使用公开 Rhodesen/arc-ios。执行 SECURITY.md 公开隐私门禁，历史泄露时暂停推送
ADR-06 | 提议 | S1–S4 支持现有路径优先，先不内置 VPN。若无可用路径，先复核路由与端点证据
ADR-07 | 提议 | S5 支持先验证无凭据协议类型，再独立评估认证。真机拒绝时暂停，不自动升级权限
ADR-08 | 已确认 | P01 USER_ACCEPTED。P02 优先现有路径，以 LocalDevVPN 为基准，其次日常代理与独立 WireGuard。StosVPN、Tailscale 不要求测试
ADR-09 | 已确认 | 优先采用可审计、许可证兼容且有实际调用证据的成熟上游；保留纯 UIKit，不引入上游 UI。以 LocalDevVPN 为基准，Surge 等效路径并列验证。无需切换代理。独立 WireGuard 暂缓，取代 ADR-08 对其优先级的安排。
ADR-10 | 实验 | D12 使用 SideStore 固定版本的 idevice。无凭据握手、验证已有记录、用户主动创建配对分离。未获真机证据前，认证及自配对不作支持承诺。

P04-A2 · 已确认。允许首次联网获取静态运行库，优先 Apple 直接下载。严禁第三方远程计算、认证或自建服务器依赖。运行库与私密初始化记录分离。静态包校验失败立即停止，禁止将专有资源提交、上传或嵌入 IPA。

ADR-10 · 已确认。撤回上一版预览。Concept 03 规则见 DESIGN，正式数据、明确空态与测试夹具隔离。模拟器审图替代界面迭代 IPA。D13 核心保持冻结，独立预览不得通过放宽钥匙串权限共享凭据。

ADR-11 · 已确认，更新 P04-A2。优先在有授权的构建阶段核实 Apple 来源、包签名及摘要，仅提取所需组件，不包含整个 APK。若无再分发依据，不预封装；自动首次初始化仍须先确认执行权和平台条款。不得把工程流程转交用户。未确定最终认证提供方，禁止缺省远端、调试不验证 TLS 及账户响应日志。

ADR-12 · 已确认，覆盖 P04-A2、ADR-11 关于辅助计算的限制。允许第三方 Mac V3 仅提供 Anisette，禁止代理 Apple 账户认证。将 Zeus 的会话绑定思路与 SideSign 的服务分层用于独立测试包。试用已完成安全适配的 MIT isideload 子集，保留可替换接口。默认候选及边界见 [认证说明](../Research/AuthEngine/README.md)。提供方不可用时停止，禁止自动轮换。暂停 Android、正式 UI 和 P05。

ADR-13 · 用户确认 P04 真机验收，固定 p04-device-verified 于 dd6733b。P05 在临时构建目录桥接固定会话模块，沿用 Bundle ID 与钥匙串，不修改登录和通信核心。设备端确认资源计划后重新读取并比较，无证书撤销路径。仅签名用户有权处理的未加密输入。优先评估 MIT zsign 的多描述文件接口，OpenSSL 负责密钥、CSR 及验证。安装和续签等待 P06。

ADR-14 · P05 本机 UDID 识别优先复用冻结 D13（`Research/TransportPrototype/RP`）的 MIT `idevice 0.1.68-ss-3e55c84` 链路，在临时构建目录以本地 `rlib` 桥接至 P05 静态库（不改 D13/P04 源码），经可信 Lockdown `GetValue("UniqueDeviceID")` 获取并严格校验 UDID 格式，与宿主描述文件交叉核验；仅当 D13 不可用且宿主描述文件唯一包含 1 台有效设备时允许回退，多设备或无设备列表时安全停止。IPA 导入参照 SideStore 与 D10 审计结论采用 `com.apple.itunes.ipa` 专属类型、复制模式及 `UIWindowSceneDelegate` 外部 URL 入口，保持 `UIFileSharingEnabled` 关闭。

ADR-15 · P05 深度优化与长期架构边界：确立 `Lightweight · Powerful · Free · Flexible` 原则。继续复用固定 MIT/Apache-2.0/zlib 栈（`isideload aa13fece`、`idevice 0.1.68-ss-3e55c84`、`zsign 9299685`、`MiniZip/zlib`、`OpenSSL 3.5.10`），不引入 `SideSign 752d1ef6`（携带 AGPL `AnisetteKit`、GPLv2 `Unicorn` 及重复归档库 `libdeflate`），不对闭源 Zeus/LCSign 内部实现作臆测。实现 `PortalRuntime` 长生命周期会话复用（25 秒 Anisette 头缓存 + 连接池）、P04 冷启动本地优先、UDID 绑定配对指纹持久化、4 态 App ID 额度模型（缺失 `availableQuantity` 不等于 0）、语义级权限引擎与独立 App Groups 映射、SideStore `#1616` 5 阶段追踪（严禁强签未授权权限）、原生零拷贝页哈希校验、流式封包 SHA-256/CRC 校验（消除二次落盘解压），以及面向 P06 的 `SignedAppBundle` 与 `SigningMaterialProvider` 解耦边界。P04 与 D13 已验收核心源码保持零修改。

ADR-16 · P05 `enroll`（`QH65B2/ios/addDevice.action`）错误码 `5405` 专项修复：经对照 `isideload aa13fece`、`SideSign 752d1ef6`、`nab138/iloader#715` 及 `altstoreio/AltStore#160` 原始响应确认，Apple `resultCode = 5405` 为服务端拒绝（开发团队已达可注册 iPhone/iPad 设备数量上限）。调整 `AppleAccountProvider.fulfill` 写入顺序为**先 `enroll` 设备、再 `issue` 证书、后 App Groups / App IDs / 描述文件**，防止 `5405` 提前消耗证书槽位；`enroll` 补齐 `DTDK_Platform: "ios"`（与 SideSign/Xcode 对齐），遇到 `35`（设备已注册）仅做只读 `listDevices` 复核而不重试写入；构建期扩展 `policy.rs` 钩子以脱敏采集 Apple `httpCode`/`resultString`/`userString`/`validationMessages`；预检计划展示团队当前已注册设备数与分类汇总（不含设备名或 UDID），冻结核心仍保持零修改。

ADR-17 · P05 Apple ID 登录「Mac 辅助服务 · 未通过」根因修复与 4 轴认证状态解耦：实测 `https://ani.sidestore.io`（DNS/TLS/V3 `/v3/client_info` 与 `/v3/provisioning_session` 均正常，后端为 `ani:6969–6972` 负载均衡）在旧/不匹配 `adi_pb` 调用 `/v3/get_headers` 时返回 `-45061`（`GetHeadersError`）。核查源码定位两处直接根因：(1) `AuthEngine/v3.py` 在 `provision(force: true)` 直接 `bail!("registration expired")` 且不回传 `-45061`/HTTP 状态码，导致所有 `-45061`、HTTP 500/502/504/403 或 WebSocket 异常均折叠为 `failed=1, code=0`（`"Mac 辅助服务 · 未通过"`）；(2) `AuthEngine/Lab.swift` 新登录（`restore: false`）仍将旧钥匙串 `saved`（含已被拒的 `adi_pb`）传入 `arca_run`，导致更换任意 Apple ID 均重复触发同一 `-45061` 死循环。在不修改冻结 `Research/AuthEngine/` 的前提下，经 `generate.py` 构建期桥接实现：同获准源安全自动重注册（绝不换服）、保留精确子阶段与 HTTP/`-45061` 诊断、新登录使用干净 Anisette 状态且保留原钥匙串直至成功、新增 `AuthState.swift` 4 轴解耦状态机（Keychain / Apple 登录态 / Mac 辅助服务 / 开发者服务）与 `arca_probe_anisette` 只读检测入口。
ADR-18 · P05 Apple ID 登录「Apple 账户 · 未通过（Stage 2, code=0）」根因修复与全链路结构化诊断：Build 6 真机验收中已通过 Stage 1（Mac 辅助服务），但在多个不同 Apple ID 上均在 Stage 2（Apple 账户）返回无错误码的 `"Apple 账户 · 未通过"`。逐行对照冻结 `p04-device-verified` 与固定上游 `isideload aa13fece`（commit `a0742ec2` / Issue `#35` / PR `#26`）定位 4 处耦合根因：(1) `ani.sidestore.io/v3/client_info` 仍返回 10 年前的 `Mac OS X;10.12.6`（`Darwin/16.7.0`），而 `GrandSlam::base_headers` 同时发送 `X-Xcode-Version: 27.0 (27A5218g)`，`AuthEngine/v3.py` 裁剪 `RemoteV3AnisetteProvider::new` 时丢失了 `isideload a0742ec2` 的现代 macOS `client_info` 升级，导致 Apple GSA 拒绝现代 2FA 账户并回落至返回 HTTP 403 的 SMS 通道；(2) `AuthEngine/v3.py` 未实现 `AnisetteProvider::resync(&self, sim: &str)`，在 Build 6 新登录全新注册后若 Apple 返回 `Status.hsc == 434`（要求 Anisette 重同步）直接触发默认 trait `bail!("anisette resync not supported")`（且上游 `apple_account.rs` 在 resync 后 `req2` 仍复用旧 `cpd`）；(3) `AuthEngine/bridge.rs::status` 仅放行 `401/503/-80046/429`，将所有 GrandSlam `ec`（`-22406`/`-22411`/`-22421`/`-20209`/`-21669`）、HTTP `403`/`412`、`hsc` 与 `repair` 全部抹零为 `code=0`；(4) `AuthState.swift` 在 Stage ≥ 2 失败时未将已通过的 Stage 1 `anisette` 轴从 `.unchecked` 同步为 `.healthy`。零改动冻结核心，在 `generate.py`/`portal.rs`/`AuthState.swift` 实现：保留 `/v3/client_info` 严格校验并在检测到 `Mac OS X;10.` 时升级为固定 `isideload aa13fece` 的现代 macOS 身份；实现 `MacProvider::resync` + 5 键白名单审计 + `req2` 刷新 `cpd`；全链路 Stage 1–6 脱敏诊断（按 `DIAG_ACTIVE` 门控确保 P04 全部 18 项单测零影响）与精准中文错误映射。
