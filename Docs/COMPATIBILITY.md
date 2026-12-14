# 通信候选矩阵 · 2026-12-13

证据编号见[研究](Research/TRANSPORT.md)。所有行均适用以下共同字段，未实测项均为 UNVERIFIED。

- 真机 iPhone 与 iPad 分开，按 15.x、16.x、17.x、18+ 寻找可用样本，记录确切系统构建和工具版本。免费个人团队优先，付费团队对照。均未确认兼容，未确定最低系统。
- Arca 只请求普通网络连接，局域网隐私按 S6。外部隧道授权归提供方。协议类型查询计划不带配对文件，是否获答未知。可信会话另需适用配对材料。首次 Xcode 部署需 Mac，后续配对是否能免电脑未知。表中“电脑”只指额外路径配置。
- 源码证实只覆盖上游处理方式。表中“未知”包含不能由产品说明确定的权限、离线和首次配置条件。商店版本取本次页面快照，未确认客户端源码或再分发许可。

方式 | 外部 VPN / 特殊能力 | 外部服务器 / 完全本地可能性 | 额外电脑 | 证据与限制 | 真机要求
---|---|---|---|---|---
已有授权路径 | 不限定 / 视提供者 | 未知 / 理论可行 | 未知 | S1、S5，需明确端点 | T01、02、05、08
手动端点 | 不限定 / 按路由 | 未知 / 需核实归属 | 未知 | S6，地址本身不证明本机 | T07、09
LocalDevVPN | 是 / Packet Tunnel | 回送逻辑无需 / 候选 | 官方路径配置未要求 | S2 源码，IPv4 | T03、11、12
StosVPN | 是 / Packet Tunnel | 回送逻辑无需 / 候选 | 未知 | S2 源码，地址处理不同 | 历史记录，免测
历史 WireGuard | 是 / 隧道和本地对端 | 历史路径可本地 / 当前未知 | 未知 | S3 源码，普通配置不足 | WG-T01–10
Tailscale 社区方案 | 是 / 覆盖网及反射 | 协调与外部节点，可能中继 / 不满足 | 需另备节点 | S4 源码，节点信任风险 | 不作离线正例
[Shadowrocket 2.2.93](https://apps.apple.com/us/app/shadowrocket/id932747118) | 代理客户端 / 未知 | 规则决定 / 未知 | 未知 | 规则转发，未证明反射 | T04、06
[Surge 6.0.1](https://apps.apple.com/us/app/surge-5/id1442620678) | 外部客户端 / 未知 | 依策略 / 未知 | 未知 | [WireGuard 策略](https://manual.nssurge.com/policies/wireguard.html)不能证明本机对端 | T04、06
[Stash 5.1.0](https://apps.apple.com/us/app/stash-rule-based-proxy/id1596063349) | 外部客户端 / 未知 | 未知 / 未知 | 未知 | 版本记录提及 WireGuard，反射未知 | T04、06
[Loon 3.5.4](https://apps.apple.com/us/app/loon/id1373567447) | 外部客户端 / 未知 | 未知 / 未知 | 未知 | 产品列出 WireGuard，包回送未知 | T04、06
[Quantumult X 样例](https://github.com/crossutility/Quantumult-X/blob/093faf010a40c275f33b5b10d4ab6375c54efbbb/sample.conf) | 外部客户端 / 未知 | 依规则 / 未知 | 未知 | HTTP 健康检查不证明协议，客户端版本未知 | T04、06
其他等效路径 | 未知 / 未知 | 未知 / 未知 | 未知 | 必须有授权的明确端点 | T02、04、12

[SideStore 讨论 #368](https://github.com/SideStore/SideStore/issues/368)涉及代理规则与失败反馈，缺少一致测试条件，不据此判定支持或不支持。T 编号对应 TEST_PLAN 中 NET-T 用例。

P02 取代原测试优先级。先试用户现有路径，LocalDevVPN 作为已有安装的基准。Shadowrocket、ClashMi、Surge、Stash、Loon、Quantumult X、sing-box 客户端共享 PROXY-T01–06。独立与内置 WireGuard 分别按 WG-T03、04 对照。以上 Arca 真机结果均 UNVERIFIED。StosVPN、Tailscale 仅保留历史，不作验收项。

| 复开实测 | 配对方式 | 结果 |
|---|---|---|
| D12 · iOS 27.0.1，成功报告未重述代理 | 导入 RPPairing | DEVICE_VERIFIED 至可信服务只读查询 |
| Surge | 导入 RPPairing | 既有测试环境，D12 成功路径归属待确认 |
| LocalDevVPN | 导入 RPPairing | UNVERIFIED，暂无独立实测 |
| 任一路径 | 本机自配对 | UNVERIFIED，不能用导入结果替代 |

D13 用户验收更新（覆盖 D12 的待确认项）：

| iOS 27.0.1 | 证据 | 范围 |
|---|---|---|
| Surge | DEVICE_VERIFIED / USER_ACCEPTED | 现有路径回环与认证 |
| LocalDevVPN | DEVICE_VERIFIED / USER_ACCEPTED | 回环、认证及与 Surge 互切 |
| 文件导入与本机自配对 | DEVICE_VERIFIED / USER_ACCEPTED | 导入无闪退，复开免导入认证和只读查询，自配对可用 |
| 其他代理 | UNVERIFIED | 不外推 |
