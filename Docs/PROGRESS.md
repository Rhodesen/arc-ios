## PHASE0B-01 · SideStore 对齐核心加固与自身无 IPA 重签（TESTING，待推送 CI 与真机验收）

按用户批准清单完成全部 9 项生产核心加固（冻结核心 `Research/` 与 `Modules/TransportKit` 保持 0 diff，未触及无关未提交文件）：
1. **彻底移除 `misagent` 写入/删除**：删除 `install_profile_blocking`、`replace_profiles_blocking`、`arca_p6_install_profile`、`arca_p6_replace_profiles`、`runBatchAtomicRenewal` 与 `runAtomicFastPathRenewal`；`misagent` 仅保留只读查询用于读取设备真实到期时间，全部续签统一走与 SideStore 一致的「校验本地 IPA 存档 → `zsign` 完整重签（主应用 + `.appex` + `embedded.mobileprovision`）→ `installation_proxy` 原地升级」闭环。
2. **完整重签与安装安全加固**：新增存档 SHA-256 校验、侧车 `receipt.v2.json` 收据、版本降级/跨团队覆盖拦截、自动模式禁止静默写入 Apple 账户资源、取消 `rc == 2` 超时盲重试（仅允许零写入前置连接失败 `rc == 1/9` 重试一次）、新增诚实返回码 `18`（取消晚于 `installd` 提交）、移除自续签 180 秒提前终止门限、全部 P06 隧道操作经 `p06WorkSemaphore` 串行化、免费 3 应用守卫改用设备总侧载数并强制校验 `plan.allowDegradations == allowDegradations`。
3. **自动续签、快捷指令与后台任务修复**：实时列表失败严格 Fail-Closed（不再被冷启动缓存绕过 `vpnNotConnected`）、修复 `BGAppRefreshTask` 到期回调并发/取消清理、`forceAll` 仍尊重用户排除项、失败锁屏通知脱敏。
4. **Rust P06 引擎稳定性**：恢复 8 MiB 工作线程栈 + `Box::pin`、全部 `arca_auth_2fa_*`/`arca_p6_*` FFI 加 `std::panic::catch_unwind` 与防中毒锁、补齐 `patch_engine.py` 对 `bridge.rs:327` `skip_checks: false` 的修复以恢复补丁后完整 `cargo test --lib`、对齐 `MODERN_MAC_USER_AGENT`（`Darwin/25.6.0`）、清理读取失败时的远端 `PublicStaging` 临时文件、补齐 `profilesOk` 与通配符/SignerIdentity 回退及图标 8 秒预算 + 版本失效/卸载清理。
5. **隐私、锁屏与并发修复**：`ArcaDiagnosticLogStore` 实现正则脱敏 + `.completeFileProtectionUnlessOpen` + `clear()` 取消延迟写盘；`cleanupStaleTempWorkspaces()` 同步清理 `arca-pair-export-` 与 `arca-renew-`；`DevicePairingViewController.deinit` 补齐清理；修复 `ArcaPairingVault.exists()` 锁屏误报；`signOut()` 清理设备 Profile 缓存与自动续签账户态；`ArcaManagedAppStore` 全路径加 `archiveLock` 与剩余空间预检；多团队优先复用 `lastVerifiedTeamID`。
6. **Arca 自身证书核验与无 IPA 自重签（对齐 SideStore "Resign SideStore"）**：新增 `ArcaSelfResignInspector.swift`，直接读取运行中 `Bundle.main` 的 `embedded.mobileprovision` 与 Mach-O `LC_CODE_SIGNATURE` 叶证书 SHA-256 对比本地签名钥匙串，支持直接打包运行中的 `Arca.app` 完成无 IPA 自重签，并在资源库提供最小原生「立即重签 / 稍后再说」弹窗。

当前本机 Linux 22/22 离线检查通过；尚未提交、推送、运行 macOS CI 编译或真机实测（均 `UNVERIFIED`），等待用户确认后推进。

## PHASE0A-01 · Phase 0A+ 架构评审修订、反例加固、CI 门禁与实测（DONE）

按用户 Phase 0A+ 裁决严格限定在测试、CI 与文档边界内完成修订（零生产代码修改、零改动 D13/P04 冻结核心、零混入未提交无关文件）：
1. 修正参考契约三处真实安全缺口：① `plan_safe_profile_cleanup` 补齐目标 Bundle ID/Pattern、Team/Prefix、新 Profile 有效性/UDID/权限范围及写前 UUID 差集核验（消除 `com.a` 被 `com.b` 误删反例）；② 彻底分离 `IdentityTrustLevel`、`ProfileCompatibility` 与 `RenewalEligibility`，历史收据+单证 Profile 诚实定性为 `recordedConsistent`（高观测一致性，非密码学实时验证）；③ `BatchWriteResult` 按 `WriteStage` 与逐 App/逐 Profile 记录 5 态（确认成功/确认失败/结果未知/未尝试/清理失败），区分 `rc=17` 在连接前、首写、部分成功后的不同语义。
2. Python 与 Swift 契约套件 1:1 同步补齐 15 类对抗反例，严格区分四类证据级别（生产源码基线检查 / 参考契约模型测试 / 真实生产离线测试 / 真实设备验收），Linux 本机 21/21 全通。
3. 强化 CI 门禁：`Tests/Phase0A/run_phase0a_gate.sh --require-swift` 在 macOS 缺失 Swift 工具时硬失败不静默跳过；新增 `Tests/Phase0A/run_macos_rust_tests.sh` 同时验证冻结核心与 `patch_engine.py` 后的实际集成 P06 引擎（并如实记录 `patch_engine.py:98-107` 漏改 `bridge.rs:327` 导致补丁后根 crate `cargo test --lib` 暂不可编译的宿主原因与替代 `cargo check --lib` 路径）；同步对齐 `.github/workflows/ci-test-gate.yml` 与 `.github/workflows/arca-integrated.yml`。
4. 修订 Phase 0B 最小方案：无明确归属证据时默认保留旧 Profile、允许提取必要纯策略模块保证可测性、明确 8 MiB/`Box::pin`/`catch_unwind` 证据与覆盖边界、明确 `git revert` 仅限源码回滚。

## L10N-01 · 应用标识符

设置入口与标题接入中英文资源，统一额度、同步、续签及签名预检提示。

## SET-04 · 设置层级

自动续签移入设备与签名，插件移入应用设置，Anisette 移至通用。新增启动页、触觉反馈、IPA 下载超时、存档与重复安装偏好、临时下载清理及通用设置重置。语言打开 iOS 设置。保留旧应用存档策略，安装成功后再写入存档。

## SET-03 · 安全与其他

取代 SET-02 的入口布局。恢复三个并列入口。隐私页按本机和联网分组，诊断页分离状态、检测、记录及运行环境。关于仅保留应用介绍、版本与许可。

## SET-02 · 关于 Arca

合并首页分组，关于展示包内图标与真实版本、构建号及应用用途。环境信息移入连接诊断，预览入口保留。

## AUTO-UI-01 · 自动续签设置

主页展示基础策略、教程与高级入口、运行记录及试跑。默认剩余 3 天，不限网络与充电，启用补签及到期提醒。保留已保存偏好和旧频率映射。历史仅保留时间、状态、计数。

## PAIR-UI-01 · 设备配对

忽略启动检测前的端点更新通知。使用全宽测试按钮、原生进度指示与常驻结果。未修改配对引擎。

## LIB-02 / SET-01 · 缓存与滚动

按当前容器与 Bundle ID 定位旧 PNG，预解码前八项，共享加载任务。设置页缓存分组，合并通知并在滚动后局部更新，服务器摘要不排序。待覆盖升级及真机性能验证。

## LIB-01 · 资源库下拉刷新

改用 UIRefreshControl 的 valueChanged，列表读取中跳过重复震动与请求，防止旧回调收起新刷新。待真机验证。

# P05 · Apple ID 登录 Stage 2「Apple 账户 · 未通过」专项修复与全链路诊断（TESTING，待真机验收）

已完成 P05 构建号 6 多个 Apple ID 在 Stage 2 均报 `"Apple 账户 · 未通过"`（无错误码）的源码级根因定位与修复（构建号升至 7，沿用 `org.example.arca.authlab` 与既有钥匙串，冻结核心 `Research/AuthEngine` 与 `Research/TransportPrototype` 保持 0 diff）：
1. **4 处耦合根因**：
   - **过时 macOS `10.12.6` 身份冲突**：实测 `https://ani.sidestore.io/v3/client_info` 仍返回 `Mac OS X;10.12.6`（`Darwin/16.7.0`），与 `GrandSlam::base_headers` 发送的 `X-Xcode-Version: 27.0 (27A5218g)` 冲突；`AuthEngine/v3.py` 裁剪上游 `RemoteV3AnisetteProvider` 时丢失了固定 `isideload aa13fece`（commit `a0742ec2` / Issue `#35`）的现代 macOS 身份覆盖，导致 Apple GSA 拒绝现代 2FA 账户并回退到返回 HTTP 403 的 SMS 流程。
   - **缺失 `MacProvider::resync`（`Status.hsc == 434`）**：`v3.py` 未实现 `AnisetteProvider::resync`，新登录全新注册后若 GSA 返回 `hsc == 434` 要求重同步，直接触发默认 trait `bail!("anisette resync not supported")`（并同步修复了上游 `apple_account.rs` 在 resync 后 `req2` 仍复用旧 `cpd` 的缺陷）。
   - **Stage 2 错误码抹零（诊断失明）**：`bridge.rs::status` 仅放行 `401/503/-80046/429`，将其余全部 Apple GrandSlam `ec`、HTTP `403`/`412`、`hsc`、`repair` 与传输失败抹零为 `code=0`。
   - **UI 轴状态不同步**：Stage ≥ 2 失败时 `AuthCoordinatorState` 未将已通过的 Stage 1 `anisette` 轴同步为 `.healthy`，导致页面仍显示 `Mac 辅助服务：未检测`。
2. **构建期最小安全修复（冻结核心 0 diff）**：在 `generate.py`、`portal.rs` 与 `AuthState.swift` 中完成 `normalize_client_info`（严格先校验获准源 `/v3/client_info`，仅对 `Mac OS X;10.` 升级为固定 `isideload aa13fece` 现代 macOS 身份）、实现 `MacProvider::resync` 及 5 键白名单审计、全链路 Stage 1–6 脱敏诊断（按 `DIAG_ACTIVE` 门控保证 P04 18/18 单测零干扰）与精准中文错误映射，并补齐 Rust + Swift 离线回归单测。

当前保持 **TESTING**，已完成本次 CI 全绿构建与产物复核，等待用户真机验收：[f753594 构建通过](https://github.com/Rhodesen/arc-ios/actions/runs/49787042777)（Xcode 16.4 / iOS SDK 18.5，P04+P05 Rust 27/27、D13 RP+UDID Rust 7/7、D13 TransportKit XCTest 18/18、P05 主机 Swift/zsign/OpenSSL 8/8 测试组全通），[未签名 IPA（产物 16994337692，构建号 7）](https://github.com/Rhodesen/arc-ios/actions/runs/49787042777/artifacts/16994337692)（4,573,175 字节，SHA-256 `697fc77a0cb4b72bf976d6a1e99f42b9fcee722c9f0109a18c0b10ca0f31e827`）已下载独立核验。不进入 P06。

## 前一里程碑：P05 · Apple ID 登录「Mac 辅助服务 · 未通过」根因修复与认证解耦（33ef051 / 3d2c1ae）

已完成 P05 构建号 5 登录「Mac 辅助服务 · 未通过」全面排查与修复（构建号升至 6，沿用 `org.example.arca.authlab` 与既有钥匙串，冻结核心 `Research/AuthEngine` 与 `Research/TransportPrototype` 保持 0 diff）：
1. **实测与源码根因定位**：实测 `https://ani.sidestore.io`（DNS/TLSv1.3/V3 `/v3/client_info` 与 `wss:///v3/provisioning_session` 均正常，后端为 Caddy 负载 `ani:6969–6972`）；当已有 `adi_pb` 触发 `-45061`（`GetHeadersError`）时，`v3.py` 的 `provision(force: true)` 立即硬拒绝并折叠为 `code=0`（`"Mac 辅助服务 · 未通过"`），且 `Lab.swift` 切换新 Apple ID 时仍沿用旧钥匙串中已被拒的 `adi_pb`，导致换多个号全部复现。
2. **构建期安全修复（不改冻结核心）**：在 `generate.py` 与 `portal.rs` 中实现同获准源 `-45061` 安全自动重注册（绝不换服、严格 TLS）、透出子阶段（`client_info`/`get_headers`/`ws_connect`/`provisioning_ws`）与真实 HTTP/`-45061` 诊断、新登录（`restore: false`）使用全新 Anisette 状态且保留原钥匙串直至成功、新增 `arca_probe_anisette` 独立只读检测接口。
3. **4 轴认证状态解耦**：新增 `Research/SigningLab/AuthState.swift`，严格分离钥匙串会话、Apple 登录态、Mac 辅助服务与开发者服务状态，确保辅助服务异常绝不清除钥匙串或误判已保存会话退出登录；补齐 12 项离线认证与状态隔离回归单测。

当前保持 **TESTING**，已完成本次 CI 全绿构建与产物复核，等待用户真机验收：[33ef051 构建通过](https://github.com/Rhodesen/arc-ios/actions/runs/49770890353)（Xcode 16.4 / iOS SDK 18.5，P04+P05 Rust 24/24、D13 RP+UDID Rust 7/7、D13 TransportKit XCTest 18/18、P05 主机 Swift/zsign/OpenSSL 8/8 测试组全通），[未签名 IPA（产物 16986597124，构建号 6）](https://github.com/Rhodesen/arc-ios/actions/runs/49770890353/artifacts/16986597124)（4,564,182 字节，SHA-256 `0dc6d9976d059f25c173a8cb1e4ce8faf6da7cd995f989f5504c6eff75bdc2cd`）已下载独立核验。不进入 P06。

## 前一里程碑：P05 · `enroll` 错误码 5405 专项修复（ff30258 / 224c058）

针对真机签名 Arca IPA 在 Apple Developer Services `enroll`（`QH65B2/ios/addDevice.action`）返回错误码 `5405` 完成专项定位与修复（构建号升至 5，沿用 `org.example.arca.authlab` 与既有钥匙串，冻结核心 `d13-device-verified` / `p04-device-verified` 零修改）：
1. **根因确认**：对照 `isideload aa13fece`、`SideSign 752d1ef6` 及 `iloader#715` / `AltStore#160` 原始响应，确认 `5405` 为 Apple 服务端拒绝：`Your development team has reached the maximum number of registered iPhone/iPad devices`（该开发团队设备注册数达上限）。
2. **防资源浪费顺序调整**：`AppleAccountProvider.fulfill` 改为先 `enroll`、再 `issue` 证书、后 App Groups / App IDs / 描述文件，避免 `5405` 消耗免费证书槽位；`enroll` 补齐 `DTDK_Platform: "ios"`；遇到 `35`（已注册）仅执行只读 `listDevices` 复核，不盲目重试写操作。
3. **脱敏原始错误结构与预检可见性**：`portal.rs` 保留并脱敏采集 Apple `httpCode`/`resultString`/`userString`/`validationMessages`（剔除邮箱、UDID、长十六进制/令牌）；`SigningPlan` 预检页新增团队已注册设备数量与非敏感类型汇总及 `5405` 风险提示，且 `listDevices` 匹配支持去空格/大小写/连字符归一化。

当前保持 **TESTING**，已完成本次 CI 全绿构建与产物复核，等待用户真机先做只读预检核实账户设备与证书状态：[ff30258 构建通过](https://github.com/Rhodesen/arc-ios/actions/runs/49701347889)（Xcode 16.4 / iOS SDK 18.5，P04+P05 Rust 22/22、D13 RP+UDID Rust 7/7、D13 TransportKit XCTest 18/18、P05 主机 Swift/zsign/OpenSSL 7/7 测试组全通），[未签名 IPA（产物 16954814480，构建号 5）](https://github.com/Rhodesen/arc-ios/actions/runs/49701347889/artifacts/16954814480)（4,527,347 字节，SHA-256 `ef1a3ef016b267078d11719cf96b2e02984990aac31ad6541c5f20a75d196ae3`）已下载独立核验。不进入 P06。

## 前一里程碑：P05 · 深度优化、兼容性重构与长期工程规范（d136f05 / 8389a61）

在保留此前 UDID 识别与 IPA 导入修复及冻结核心（`d13-device-verified`、`p04-device-verified` 零改动）的前提下，完成了 P05 深度优化与兼容性重构（构建号升至 4，沿用 `org.example.arca.authlab` 与既有钥匙串，无需卸载旧版或重新登录）：
1. **核心哲学与边界确立**：将 `Lightweight · Powerful · Free · Flexible` 原则写入 `AGENTS.md`、`Docs/ARCHITECTURE.md` 与 `ADR-15`；保留固定 MIT/Apache-2.0/zlib 栈，拒绝引入 `SideSign` 的 AGPL/GPLv2/Unicorn 及重复归档库。
2. **会话性能与 P04 冷启动优化**：在 `portal.rs` 实现 `PortalRuntime`（复用 Tokio Runtime、`reqwest::Client`、`AnisetteClientInfo`、`GrandSlam`、25 秒 Anisette 头缓存、按 `(origin, adsid, sha256(token), record_id)` 隔离、`arca_portal_cancel`/`arca_portal_invalidate`、结构化 `stage+code+readonly` 诊断与网络计数）；在 `generate.py`/`Panel.swift` 实现 P04 冷启动本地状态优先（不阻塞首屏、不无条件联网、不前后台重验）。
3. **UDID 持久化与 `SigningMaterialProvider`**：D13 确认后的 UDID 绑定 RPPairing SHA-256 指纹持久化至 Keychain，普通切后台不清空，明确区分缓存 UDID 与 D13 在线态；抽象 `SigningMaterialProvider`（`AppleAccountProvider`、`CachedMaterialProvider` 本地有效缓存零网络请求、`LocalCertificateProvider` 纯离线本地证书签名）。
4. **不可变 `SigningPlan`、4 态额度模型与语义权限引擎**：区分免费/付费/未知团队及 4 态额度（`noNewRegistrationNeeded`/`sufficient`/`exhausted`/`unknown`，缺失 `availableQuantity` 不再误判为 0；正确识别错误码 37）；确认后直接执行最小必要写入（消除二次完整预检）与 `PartialWriteLedger` 局部恢复；新增语义权限引擎与独立 App Groups 映射（保留多组不合并、支持通配符/数组/嵌套/钥匙串前缀重写、显式确认可选降级、保守拦截私有/未知与免费核能力、对 `increased-memory-limit` 实行 SideStore `#1616` 5 阶段追踪，严禁强签描述文件未授权权限）。
5. **单次解包、原生校验、`SignedAppBundle` 与极简单页界面**：IPA 单次解包 + 扩展按 `NSExtensionPointIdentifier` 精准分类与可逆原地移除（同步清理 `SC_Info/Manifest.plist`）；新增原生 C++ 零拷贝页哈希校验（`p5_verify_pages`）与流式封包 SHA-256/CRC 校验（`p5_pack_verified`，消除二次落盘 `checked/`）；优先输出已验证 `SignedAppBundle` 并按需导出 IPA；重构 `Panel.swift` 为「导入 IPA → 单页签名计划 → 确认并签名 → 按需导出」极简流程。

当前保持 **TESTING** 状态，已完成 CI 全绿构建与产物复核，等待用户真机验收：[d136f05 构建通过](https://github.com/Rhodesen/arc-ios/actions/runs/49670765403)（Xcode 16.4 / iOS SDK 18.5，P04+P05 Rust 21/21、D13 RP+UDID Rust 7/7、D13 TransportKit XCTest 18/18、P05 主机 Swift/zsign/OpenSSL 7/7 测试组与 5 轮离线微基准全通），[未签名 IPA（产物 16943085629）](https://github.com/Rhodesen/arc-ios/actions/runs/49670765403/artifacts/16943085629)（4,514,694 字节，SHA-256 `cffa18146d3fc2c1bd68e9b977f315e47fe43be8e4db6bb3e2890b1a12fe514f`）已下载独立核验。真实 Apple 账户签名、热缓存网络实测、真机冷启动与权限运行时生效仍为 `UNVERIFIED`，禁止进入 P06。

## 前一里程碑：P05 真机阻塞修复（f6ae18d / 653a0e4）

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
