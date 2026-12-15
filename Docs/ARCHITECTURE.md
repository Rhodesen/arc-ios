# 候选边界 · UNVERIFIED

每行给出候选接口与测试观察点。调用者定义窄协议，AppCore 组装实现。依赖仅沿表中方向，禁止反向引用和循环。各层按需使用底层安全、存储和诊断接口，测试时替换为内存实现。

模块 | 输入 → 输出及测试重点 | 业务依赖
---|---|---
AppCore | 用户意图 → 用例结果，取消传播 | 各用例、DesignSystem
DesignSystem | 视图状态 → UIKit 事件，动态字体 | 无
RefreshKit | 到期列表 → 执行报告，时钟与重试 | NativeAppKit
NativeAppKit | 安装请求 → 安装状态，失败回滚 | SigningKit、DeviceKit
SigningKit | 包与额度快照 → 签名计划和产物，扩展超额 | AuthKit、PackageKit
AuthKit | 授权请求 → 会话引用，过期失效 | 无
DeviceKit | 设备请求 → 服务结果，配对失效 | TransportKit
TransportKit | 候选路径 → 协议验证结果，超时与误判 | 无
PackageKit | 归档 → 清单或新版本，拒绝越界路径 | 无
RuntimeKit | 实例标识 → 生命周期事件，隔离与恢复 | PackageKit、InjectionKit
InjectionKit | 插件清单 → 兼容决策，默认禁用未知项 | PackageKit
StorageKit | 实例键 → 数据快照，迁移中断 | 无
SecurityKit | 访问请求 → 受限引用，拒绝越权 | 无
DiagnosticsKit | 事件 → 脱敏记录，敏感字段丢弃 | 无

P08 前按验证需要逐项试验。逻辑边界不保证进程隔离。

## P01 提议 · 最小 TransportKit

依据 [S1–S6](Research/TRANSPORT.md)。P02 只需要候选来源、串行协调器、可替换的连接与协议校验。错误、能力和诊断是值类型。DeviceKit 后续负责配对与具体服务，向协调器注入所需能力检查，TransportKit 不持有秘密。

1. ExistingRouteProvider 只返回本次已授权且网络代次匹配的上次成功端点或用户已确认的现有路径提示。冷启动无可信提示时明确报告空结果。NWPathMonitor 不能推导端点。禁止读其他应用配置、扫描子网或按 VPN 名称猜地址。
2. 每轮去重，先试此前成功者，再按用户优先级。现有路径全部不可用才读取主动保存的 CustomEndpointProvider。冷启动可由用户提供地址。首个达到目标等级者胜出，取消余项。拒权、身份不符或需配对时停止，不向其他地址重放认证。无后台轮询，不操控 VPN。
3. 分别记录候选来源、目标地址及端口的连接结果、TCP 建连、协议语义、身份与配对、指定服务、实际业务结果。TCP 成功可同时作为该时刻该端口可达的证据，不额外发探测流量。未知与失败分开。连接就绪仅限当前目标。P02 只显示“协议响应已验证，身份未验证”，正式 Environment ready 须达到当前用例全部必需等级，不预告续签成功。
4. 仅内存缓存通过的端点和时间，候选有效期暂定 60 秒。切网、断连、锁定状态变化、前台恢复、配对变更或超时即取消旧任务，递增代次，丢弃迟到回调。重新执行检查，缓存不能替代认证。

错误 | 判定与建议
---|---
无候选 | 请确认现有路径或手动填写授权端点
不可达 | 明确拒绝或无路由，核对目标与端口
超时 | 指明连接或应答阶段，检查路径后手动重试
握手失败 | 应答类型、格式或长度错误，核对协议
缺少配对 / 配对失效 | 分别提示准备材料或重新授权，禁传给其他端点
认证失败 | 停止并核对设备身份，不自动重试
服务不可用 | 区分未授权与未启动，检查目标服务条件
系统不兼容 | 仅依据已验证版本限制，其他情况标未知
权限缺失 | 有明确拒权证据才引导检查相应系统设置
网络变化 | 标为中断，稳定后仅复验一次

只有已确认无可用路径时才提供可选路径说明（例如 LocalDevVPN），不重复弹窗。无候选不证明用户没有开启 VPN。

## P02-A 实现

SwiftPM 的 TransportManager actor 只接收明确授权的 IPv4 端点。现有路径、仍获授权的 60 秒内存缓存、有来源的提示、手动地址依次去重，单轮最多四个，每个一次。空输入不猜地址。相同请求共享任务，其他并发请求返回 busy。调用 invalidate 取消整个轮次，丢弃旧结果并清缓存。前后台 setActive 控制准入。手动 Retry 启动新轮次。

Probe 在独立任务用非阻塞 POSIX TCP，Darwin 与 Linux 条件编译，25 毫秒轮询取消、每阶段 3 秒上限。选择共享实现便于实测相同帧逻辑。L0 仅候选，L1 随 L2 建连成立，不独立推断。L3 核对 QueryType 类型（XML 或二进制 plist），限制 64 KiB、平面字符串字典、最多 16 键。其他设备协议不在本次支持范围。明确配对错误停止，未知语义拒绝。未认证，不进入 L4。回送服务及 peer 错误仅保留分类，未直接观测时不得报告。诊断仅导出等级和固定枚举。

## 产品工程哲学与 P05 签名核心边界

Arca 长期架构目标：**Lightweight · Powerful · Free · Flexible**（轻量、强大、自由、灵活、高稳定、高安全、长期可维护）。借鉴 SideStore、SideSign、Zeus、LCSign、Feather、zsign、LiveContainer 的成熟经验，但不照搬历史技术债、冗余依赖或未经验证的上游假设。

P05 签名核心严格解耦材料获取与本地签名执行（零 UIKit 依赖）：

- **长生命周期会话运行时（`PortalRuntime`）**：复用 Tokio `current_thread` Runtime、`reqwest::Client` 连接池、`AnisetteClientInfo` 与 `GrandSlam`；Anisette 认证头按 25 秒 TTL 缓存并按 `(origin, adsid, sha256(token), record_id)` 隔离，支持显式取消（`arca_portal_cancel`）与会话失效（`arca_portal_invalidate`）。
- **P04 冷启动本地优先**：启动只读 Keychain 状态，不触发无条件网络认证与前后台重验，按需联网。
- **本机身份持久化**：D13 验证通过的真实 UDID 绑定 RPPairing SHA-256 指纹持久化至本机 Keychain，明确区分“已缓存 UDID”与“D13 当前在线连接”，普通前后台切换不清空。
- **签名材料提供方（`SigningMaterialProvider`）**：
  - `AppleAccountProvider`：4 态 App ID 额度模型（`noNewRegistrationNeeded` / `sufficient` / `exhausted` / `unknown`）、App Groups 按原组独立映射、局部写入恢复账本（`PartialWriteLedger`）、确认后直接执行最小必要操作（不再二次完整预检）。
  - `CachedMaterialProvider`：本地有效证书、已确认设备与未过期且满足权限的描述文件齐全时零网络请求签名。
  - `LocalCertificateProvider`：纯离线本地私钥/证书/描述文件签名，不依赖 Apple ID、VPN 或 Anisette。
- **不可变计划与语义权限引擎（`SigningPlan` / `EntitlementEngine`）**：按组件分析基础身份、分发元数据、可配置能力、可选付费降级、核心付费阻断、私有受限与未知权限；遵循 Apple TN3125 与 SideStore `#1616` 5 阶段追踪，严禁向 Mach-O 强行签入描述文件未授权的权限。
- **单次解包与 `SignedAppBundle` 输出**：IPA 单次解包、扩展原地切换/移除（同步清理 `SC_Info/Manifest.plist`）、原生 C++ 零拷贝 4 KiB 代码页 SHA-256 校验（`p5_verify_pages`）与流式封包校验（`p5_pack_verified`，消除二次落盘解压 `checked/`）；默认输出已验证 `SignedAppBundle`（为 P06 直接安装解耦），按需导出 IPA。
