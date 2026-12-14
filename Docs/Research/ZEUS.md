# P04-Z1 · Zeus 与 SideStore（2026-12-14 快照）

## Zeus

[官网](https://getzeus.app/) · [官方源](https://repo.getzeus.app/) · [3.7.2 Build 31 公开包](https://repo.getzeus.app/assets/apps/zeus/Zeus-3.7.2-31.ipa)。核对源内 Build 11–31 的版本记录、最新包 Info.plist、公开本地化帮助。未运行客户端或观察真实账户流量。下列提示只说明产品设计，不能证明代码分支会执行、服务端行为或成功率。

|版本|官方记录与边界|
|---|---|
|3.1.2 #11 → #12（10 月 21 日）|先引入设备端登录，同日因 Apple 认证变化改为 Mac 服务器优先。|
|3.1.3 #13（10 月 22 日）|本地移入实验项。后续记录未见恢复本地优先的声明。|
|3.1.9 #19 至 3.4 #23|增加自备证书与描述文件导入、快捷指令批量续签、验证码重发、证书详情与导出、充电自动化及证书替换提示。|
|3.7 #29 至 3.7.2 #31（12 月 14 日）|引导区分 Apple 账户和现成证书。最新版本的安装改动不能证明认证修复。|

在 zh-Hans.lproj/Localizable.strings 按 plist 原顺序从 0 计数，可复核以下线索。

- 119、124、153–159、1065、1119、1387、1421、1424 提及 V3、Mac 优先、Windows 有时被拒、Android ADI 与声称的平台不一致可能被拒。登录期间沿用提供方，切换可能触发二次验证。**设备端失败后可能转服务器**，触发范围、是否先征得同意未验证。运行库来源与计算位置是两个维度，服务器标签无法证明底层实现。未找到 Apple 官方全面封禁的依据。
- 146–169、1285–1304 描述受信任设备或短信验证、开发者令牌未签发及会话过期。产品声称账户和密码只交给 Apple。验证码、令牌、远端收到的具体字段、密码是否留存、会话恢复方式均 UNVERIFIED。不能从支持自动续签推断密码存储。
- 163、356、543、966、1304、1388 描述登录后申请或替换证书，自备证书及描述文件存入钥匙串，另有可选加密备份。未验证其申请接口和免费团队描述文件签发。已有证书不能解决首次免费账户授权。
- 未从官方入口确认可独立复用且授权清晰的 Zeus 认证源码。仅参考行为，不引入其代码、二进制或备份路径。

复核 SHA-256（本次取样，不作为官方签名证明）：

- 源 JSON `fb6255ec46fb77598dbe5fb21e741a3e5cd9d51a1674f77b78b0ecdea413b9f0`
- IPA `474b6245e75e4108d7b56e5b09170c82d10d50a92af3ee29bef9c6a457a156bf`
- 简中资源 `e942c73744223ac131c92082843ef0a2ec25c4f10e5b94967cc2f01a33cc6131`

## SideStore 与 SideSign

[0.6.4](https://github.com/SideStore/SideStore/releases/tag/0.6.4) 固定 SideSign 7f818429fe。[GitHub 最新正式发布条目](https://github.com/SideStore/SideStore/releases/tag/0.7.0-alpha) 名称带 alpha，固定 a731c0d5a9。[nightly 快照](https://github.com/SideStore/SideStore/tree/cd260851ae99bf1fc946b123db24e89c8cd21dc6) 与 [develop 快照](https://github.com/SideStore/SideStore/tree/613382511840fe3a8bcbb604eeb16edee492ce8e) 均固定 [752d1ef6](https://github.com/SideStore/SideSign/commit/752d1ef602aa792a432ffa1e71646dc1ecf7363c)，包含 409 双重验证重试。后三者的提供方选择文件相同。[PR 1809](https://github.com/SideStore/SideStore/pull/1809) 关于 503/401 和远端回退仍未合并。作者在 Testing 中注明 iOS 27 登录仍在验证。[1790](https://github.com/SideStore/SideStore/issues/1790) 和 [1793](https://github.com/SideStore/SideStore/issues/1793) 属用户报告，不能把提议算入 nightly。

- [提供方](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Anisette/AnisetteProvider.swift#L13-L43) 在本地分支直接返回，远端分支允许轮换。[V3 客户端](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/Anisette/RemoteAnisetteDataProvider.swift#L53-L192) 向运营者提供标识符、注册交互数据及可复用注册材料 adi_pb。Base64 不保密。该调用未见账户密码、验证码或开发者令牌。运营者仍可关联来源 IP、时间及重复请求，存在留存、服务失效和返回错误材料的风险。不能据此认定 Zeus 载荷一致。
- [账户管理](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Auth/AuthManager.swift#L26-L51) 检查钥匙串账户及密码或 Xcode 令牌。存在记录不代表授权仍有效。[认证](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/DeveloperPortal/Authentication.swift) 分开处理登录、按需双重认证、开发者令牌。[开发者服务](https://github.com/SideStore/SideSign/tree/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/DeveloperPortal) 的 Teams 查询团队，Certificates 在客户端生成密钥与签名请求，AppIDs 注册标识，Profiles 创建与下载描述文件。未确认该固定版本独立复用许可，暂不复制。

## Arca 选型

两者均无可比的免费账户样本分母。Zeus 依赖运营方适配，客户端黑盒审计成本高。SideStore 的分层可核查，但需维护 Apple 接口变化、上游许可和提供方策略。没有证据证明只有远端可行，亦无当前纯本地端到端通过证据。

1. 默认保持零第三方计算。认证引擎只向 Apple 发送账户认证请求，提供方只负责生成材料，不接收账户、密码、验证码或服务令牌。会话绑定提供方，提供方不可用就停止，禁止轮换。保留本地实验及隔离测试，不锁定引擎。
2. 若另获明确批准，可先审计单一 Mac 提供方的运营主体、实际平台、出站字段、保留和删除政策。批准评估不自动授权接入。
3. 验收逐项记录真实登录、按需双重验证、开发者令牌、免费团队只读查询、重启恢复。分开记录 HTTP 401、服务错误 -80046 和提供方故障，不从单一错误推断平台封禁。证书和描述文件另验，禁止为验证登录擅自创建或吊销证书。
