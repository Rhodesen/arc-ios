# 通用回环证据 · 2026-12-13

下列编号供矩阵及测试引用。源码行为 SOURCE_VERIFIED，推论和 Arca 真机效果 UNVERIFIED。完整 SHA、版本与许可见[上游索引](../DEPENDENCIES.md)。

## S1 · SideStore 的边界

[官方准备说明](https://github.com/SideStore/SideStore-Docs/blob/bda94bf29c2a785a28a24b10d61127249325fa8b/docs/installation/prerequisites.mdx)采用电脑上的 iloader 与 LocalDevVPN。[发布快照 0.7.0-alpha](https://github.com/SideStore/SideStore/blob/6032424a0e56c1c319762e786099bdd9186a238b/SideStore/Core/DeviceApi/MinimuxerWrapper.swift#L123-L179)存在本地 VPN 与远端模式，固定 minimuxer 为 98c3c79982f813878e922ab42f9545314a700f0c。[开发分支包装层](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/DeviceApi/MinimuxerWrapper.swift#L160-L261)绑定配置并传入配对资料，固定子模块 f7799c4，与本次 minimuxer 样本一致。

[连接管理](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/Sources/Services/DeviceConnectionManager.swift#L102-L244)从隧道信息推导候选，支持覆盖地址与 TCP 探测。TCP 只能筛选，不能证明配对。minimuxer 在此版本负责路径与设备网关编排，不能用旧版 Rust 架构概括。上游推荐某应用与源码允许配置其他路径可以同时成立。

## S2 · 本机包流与替代条件

[LocalDevVPN 工程版本](https://github.com/jkcoxson/LocalDevVPN/blob/7b4ebe74c42ec05a02f91b44c62c42b1cfd9240d/Build.xcconfig)、[扩展权限](https://github.com/jkcoxson/LocalDevVPN/blob/7b4ebe74c42ec05a02f91b44c62c42b1cfd9240d/TunnelProv/TunnelProv.entitlements)、[包处理](https://github.com/jkcoxson/LocalDevVPN/blob/7b4ebe74c42ec05a02f91b44c62c42b1cfd9240d/TunnelProv/PacketTunnelProvider.swift#L54-L96)显示 Packet Tunnel 给虚拟接口设置 IPv4 路由，选中的流量进入 packetFlow，交换 IPv4 源与目的地址后写回系统。该处理循环未见远端转发。不能据此声称整个客户端永不联网。[StosVPN](https://github.com/SideStore/StosVPN/blob/010bc141e6c2303b218924686f830e3249c66842/TunnelProv/PacketTunnelProvider.swift#L29-L59)条件替换设备与虚拟地址再回写，算法有别。[版本](https://github.com/SideStore/StosVPN/blob/010bc141e6c2303b218924686f830e3249c66842/Build.xcconfig)取自工程，均未核实商店二进制一致性。

VPN 管理隧道生命周期，虚拟接口承接被路由的包，回环地址只指向本机网络栈，代理承担具体转发。普通 localhost 监听并不保证系统服务可达。上述处理支持纯本地数据面的假设，未证实首次配置、离线重启或 IPv6。只要替代路径能在授权范围内通过同样协议、身份与目标服务检查，就无需指定品牌或内置 VPN。没有证据要求统一固定子网。

## S3 · 历史 WireGuard

[0.3.1 发布](https://github.com/SideStore/SideStore/releases/tag/0.3.1)的 SideStore.conf 仅检查路由存在与端点属本机，未保存密钥。[当时启动入口](https://github.com/SideStore/SideStore/blob/c30afd042ec8f5c2e716adc0bf538827ec8ad242/AltStore/AppDelegate.swift#L118)调用本机 em_proxy。[WireGuard Apple](https://github.com/WireGuard/wireguard-apple/blob/2fec12a6e1f6e3460b6ee483aa00ad29cddadab1/Sources/WireGuardKit/PacketTunnelSettingsGenerator.swift#L165)按 AllowedIPs 建立路由。[em_proxy](https://github.com/jkcoxson/em_proxy/blob/f7104143278a907305103de848dadbb4189fa7ea/src/lib.rs#L127-L174)收 UDP、解封装、交换内部 IPv4 地址、再封装送回。组合模型为应用流量 → 隧道路由 → 本机 WireGuard 对端 → 反射 → 隧道回注 → 本机服务。未确认当年二进制的 em_proxy 精确构建。通用 WireGuard 客户端缺少对应本地对端时没有这种保证，P02 不移植旧代理。

## S4 · Tailscale

[官方术语](https://tailscale.com/kb/1155/terminology-and-concepts)区分协调服务器和数据通道，[DERP 实现](https://github.com/tailscale/tailscale/blob/903eec7d3ffe8de9152dd2ac0e68803ecc119c2b/wgengine/magicsock/derp.go#L790)表明中继是可能路径，直连不等于无控制面。[社区 tsnet 节点](https://github.com/gw31415/sidestore-tailscale/blob/441673cc17bde80370061da43ac9e6be0297b9d1/cmd/sidestore-reflector/main.go#L68-L93)和[反射逻辑](https://github.com/gw31415/sidestore-tailscale/blob/441673cc17bde80370061da43ac9e6be0297b9d1/internal/reflecttun/packet.go#L1-L46)依赖另一个可达节点，且源码警告缺乏逐设备限制。[另一实现](https://github.com/shiqi917/sidestore-vpn-tailscale/blob/94cf7c15d37cec8ee3709464894c2225c58e17b0/src/main.rs#L37-L65)用 TUN 处理指定地址。[第三个样本](https://github.com/AnthonY-Dole/sidestore-tailscale-reflector/blob/72e9ed06c1e9d553ea205f299c930c0cc3b78f9b/src/main.c#L160-L193)也有反射处理。均为社区方案，非官方集成证据。反射器与 DERP 职责不同，前者完成回送，后者仅中继。自管节点仍是外部依赖。未证明单机官方客户端可完成回环，排除为核心前提。

## S5 · 协议与可信度

[libimobiledevice](https://github.com/libimobiledevice/libimobiledevice/blob/0d84d1cccc8704cc1038aa63fb8658ff19dbfaa6/src/lockdown.c#L358-L395)提供 QueryType，调用方在[会话前](https://github.com/libimobiledevice/libimobiledevice/blob/0d84d1cccc8704cc1038aa63fb8658ff19dbfaa6/src/lockdown.c#L647-L776)核对类型，再开始会话。[idevice 提供器](https://github.com/jkcoxson/idevice/blob/49e95846aede47a819177fcd51fcfbf92f1087a1/idevice/src/provider.rs#L41-L66)抽象连接和配对数据，[协议层](https://github.com/jkcoxson/idevice/blob/49e95846aede47a819177fcd51fcfbf92f1087a1/idevice/src/services/lockdown.rs#L247-L370)区分会话与服务启动。两者是设备客户端实现，均不能创造可达路由。

[网关](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/DeviceGateway/idevice/IdeviceGateway.swift#L173-L288)包含传统 Lockdown 和远程配对隧道分支。[状态读取](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/DeviceGateway/idevice/IdeviceGateway.swift#L652-L685)可需配对会话，[安装代理](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/DeviceGateway/idevice/IdeviceGateway.swift#L770-L779)有不同连接入口。P02 仅验证无敏感输入的类型应答，匹配也可能被仿冒。已认证会话、服务授权、安装和续签分别留待 P03 以后。各服务是否额外要求解锁、开发者模式或开发者映像未逐系统核实，不以单一条件概括。

## S6 · iOS、账户与发现

[Apple 能力表](https://developer.apple.com/support/app-capabilities/)的 Network extensions 行勾选 ADP、ADEP，免费 Apple Developer 列为空。因此不将自建 Packet Tunnel 列为个人团队方案。付费资格仍需匹配签名配置和用户授权。使用现有路径的普通客户端不申请隧道扩展，免费签名实际运行待 T11。

[Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)涵盖 iOS 14 起本地网络隐私、出站 TCP 与 Bonjour。该文区分 Wi-Fi、以太网与 VPN，按实际目标和路由判断，不能将所有超时都归为拒权。涉及局域网时准备用途说明，Bonjour 浏览需声明类型，P02 不使用广播或浏览。[NWPathMonitor](https://developer.apple.com/documentation/network/nwpathmonitor)仅提示变化，[NWConnection](https://developer.apple.com/documentation/network/nwconnection)只连明确目标，不能从路径状态取得可信设备地址。

[上游安装说明](https://github.com/SideStore/SideStore-Docs/blob/bda94bf29c2a785a28a24b10d61127249325fa8b/docs/installation/install.mdx)对 15、16–17 和 18+ 分组，16 起包含开发者模式步骤，18+ 信任流程需另测。S5 中 17 前后的分支差异属于实现证据，不能推出所有 17+ 服务强制同一隧道。Arca 最低版本未定。

## S7 · P02 定向复核（2026-12-13）

- S2 固定提交的 LocalDevVPN PacketTunnelProvider 第 49–65 行分别配置接口和 peer。设备目标用提供方明确标为 Device IP 的值，不能把本端接口地址当对端。SideInstaller [更新记录](https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/CHANGELOG.md#L8-L21)报告下架，未核实各地区商店现状。仅对已安装用户安排对照。
- SideInstaller [v2.4.2 NetworkStatus](https://github.com/FrizzleM/SideInstaller/blob/bd0b51513f16bcb1d7236c0b5668ba19cd91b2d6/ios-app/NetworkStatus.swift#L68-L179)按目标和路由来源缓存探测，区分全隧道与定向路由，295 行检查本机地址。[变更说明](https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/CHANGELOG.md#L625-L638)提及 Shadowrocket、ClashMi 直连规则。源码将连接拒绝也算有响应，不能作为 L2 或 L3 依据。直连规则只选路，TUN 是否回注取决于提供者。Arca 不用品牌、默认路由或接口存在作门禁。
- [v2.5.0 Swift 编排](https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/ios-app/Loopback.swift#L83-L204)调用回送检测，观察前后台并按活动调整服务。[Rust peer](https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/rust-core/src/wireguard.rs#L420-L568)在本地处理 WireGuard 包，交换内部地址，绑定失败记录状态并重试。客户端管理配置，隧道运输，peer 回送，设备客户端检查协议。与 S3 的 EMProxy 属同一分工，不能据此保证特定配置互通。[维护者说明](https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/NOTES.md#L1738)及[使用页](https://sideinstaller.net/loopback.html)作辅助材料。上游关于飞行模式、后台与 iOS 27 配对的观察不能外推为本应用类型查询结果。
- [jkcoxson/minimuxer](https://github.com/jkcoxson/minimuxer/blob/6ae94902a90c67bfea1a1ebacd4cda8bb576e943/src/lib.rs)是独立 Rust 快照，不能替代 S1 已核对的 SideStore 子模块。[子模块协议常量](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/Common/MinimuxerConstants.swift#L12)为传统 Lockdown 端口提供依据。类型查询按 S5，不探测其他服务。

现有路径优先。仅有普通 WireGuard 客户端且无匹配 peer 时缺少回送环节。P02-A 不具备证明需自建 peer 的设备证据。先在现有授权路径做 WG-T01–05。若证实缺口且通过库审查，另行设计仅回环监听、可停止的服务。端口冲突先验证原路径，不抢占，不把任何超时推断为端口被占。公开兼容密钥不能保密或认证用户，不导入密钥。应用不实现密码学。

## P02-B 定点复核

[LocalDevVPN 默认值](https://github.com/jkcoxson/LocalDevVPN/blob/7b4ebe74c42ec05a02f91b44c62c42b1cfd9240d/LocalDevVPN/Constants.swift#L15-L16)中对端与本端接口不同。S1 包装层第 173 行允许覆盖对端，S7 的 minimuxer 端口适用于传统 Lockdown。S7 代理的路由证据只用于选择目标，RSD 路径未必提供同一服务。

[QueryType](https://github.com/libimobiledevice/libimobiledevice/blob/0d84d1cccc8704cc1038aa63fb8658ff19dbfaa6/src/lockdown.c#L355-L395)在上游发起配对会话前调用。[帧实现](https://github.com/libimobiledevice/libimobiledevice/blob/0d84d1cccc8704cc1038aa63fb8658ff19dbfaa6/src/property_list_service.c#L124-L246)印证四字节大端长度、XML 请求、XML 或二进制 plist 应答。在该传统路径上未见类型查询需要额外封装。P02 保留 64 KiB 上限与平面字符串字典，补充二进制响应，仅接受匹配类型且没有错误或失败的结果。不同 iOS 版本的路由、会话前应答和服务可用性仍需实测。拒绝不代表必须配对。

### D2 针对首帧 EOF 复核

当前固定源码中，[SideStore 的端口分支](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/DeviceApi/MinimuxerWrapper.swift#L175-L191)与 S5 网关按配对类型选择不同服务。SideInstaller [Engine](https://github.com/FrizzleM/SideInstaller/blob/ea834582793324b6e8feb265667f41ca6c1e62d6/ios-app/Engine.swift#L341-L350) 和 [DeviceConnection](https://github.com/FrizzleM/SideInstaller/blob/ea834582793324b6e8feb265667f41ca6c1e62d6/ios-app/DeviceConnection.swift#L349-L375) 在记录齐备时从 iOS 26.4 起优先远程配对。[上游观察](https://github.com/FrizzleM/SideInstaller/blob/ea834582793324b6e8feb265667f41ca6c1e62d6/NOTES.md#L1072-L1085)为重置，不能等同本次 EOF；未确认用户版本。LocalDevVPN S2 做包回送，不能保证服务。其他代理可在上游连接失败时关闭客户端流，未证实本次由代理触发。

libimobiledevice 在类型查询后处理版本与会话，Label 是客户端标签。ProtocolVersion 属 Pair 请求（idevice S5 第 509–516 行）。idevice 的 connect 只构造传统客户端，业务会话另建。与 S5 一致的帧无需另加配对字段。TCP 两次写与整帧写均不保证分包边界。若实际工作的路径是远程配对，须评审 P02/P03 边界，不把该端口当传统查询入口，不读取配对记录。

### D11 · 现有 Remote Pairing 记录，P02-C / P03-A

- [SideStore 6133825](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/DeviceApi/MinimuxerWrapper.swift#L15-L78) 传入后端及 RP 端口，优先覆盖值、已发现值、默认值；可按 Bonjour 重新解析。锁定的 [minimuxer 常量](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/Common/MinimuxerConstants.swift) 为 TCP 49152 和 _remotepairing._tcp。它们不等同于传统 Lockdown 62078。[地址来源](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/Sources/Services/DeviceConnectionManager.swift#L220-L290)包括回送对端和显式覆盖。Surge 的实际 Device IP、入口端口与后续协商端口可达性不能从旧 EOF 或软件名称推出。
- [IdeviceGateway](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/DeviceGateway/idevice/IdeviceGateway.swift#L141-L302) 解析 RP 文件并以 pair_if_needed=false 调用 [SideStore/idevice 3e55c84](https://github.com/SideStore/idevice/blob/3e55c8486b2057e40c1f74aaaa1155c82341cf76/ffi/src/tunnel_provider.rs#L327-L373)。此分支直接 TCP → RP JSON 握手 → 已有配对验证 → 加密请求动态监听端口 → 同一对端第二条 TCP → TLS-PSK / CDTunnel → 用户态网络栈 → 隧道内 RSD。另一个 RemoteXPC 分支先做 RSD，不适用于此入口。
- D11 独立桥接 [idevice 0.1.68](https://github.com/jkcoxson/idevice/blob/d32c8189c51c2789496b0768039419c3705498c3/idevice/src/remote_pairing/mod.rs#L109-L300)。直接调用 attempt_pair_verify 和 validate_pairing，禁止通用 connect 自动配对。配对步骤成功只表示库未报验证错误；记录中的公钥属于本地主机，不能独立固定对端身份。[可信 Lockdown](https://github.com/jkcoxson/idevice/blob/d32c8189c51c2789496b0768039419c3705498c3/idevice/src/services/lockdown.rs#L24-L34) 经 RSD 端口 check-in，只读 GetValue(ProductVersion)，校验后丢弃值。成功不证明签名服务、L4 身份绑定或全部 L5 服务。仅在本人明确可信的本机回送路径上测试。

### D12 · 单独验证路径

[SideStore 已配置对端与无线配对](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Views/Settings/Advanced/PairingFile/WirelessPair/WirelessPairViewModel.swift#L113-L128) → [minimuxer](https://github.com/SideStore/minimuxer/blob/f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb/DeviceGateway/idevice/IdeviceGateway.swift#L2012-L2065) → [SideStore idevice](https://github.com/SideStore/idevice/blob/3e55c8486b2057e40c1f74aaaa1155c82341cf76/idevice/src/remote_pairing/mod.rs#L121-L148)。D12 分开调用同一库的握手、验证与配对，避免已有凭据失败时自动触发新配对。系统同意流程以外需要额外 PIN 的目标明确停止。只允许新建记录，保存后另行验证。
[SideInstaller 的端口观察](https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/NOTES.md#L1225-L1250)说明默认端口可能被占用。保留本机 Bonjour 和手动覆盖，不做大范围端口扫描。LocalDevVPN 使用设置的 Device IP，不能用自身虚拟接口地址代替。Surge 目标以该规则实际回送的端点为准。握手只能证明 RP 协议响应，不能单独证明对端就是本机。
