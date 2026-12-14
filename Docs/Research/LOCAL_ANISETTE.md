# P04-A · 本地 Anisette 可行性

**P04-A2** 允许首次下载静态资源，禁止向第三方提交认证数据、委托计算或要求用户自建服务。已定位 Apple 官方包。资源来源、执行许可和实际本地生成分别验收。

## 运行依赖

- SideStore（AGPL-3.0）[认证入口](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Auth/AuthManager.swift#L99-L118) 经 [提供方](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Anisette/AnisetteProvider.swift#L14-L19) 选择本地分支。[本地管理器](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Anisette/OnDeviceAnisetteManager.swift#L46-L79) 取钥匙串记录、内存初始化、回存新记录。[SideSign](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/Anisette/AnisetteDataManager.swift#L483-L505) 支持传入本地目录。SideStore 选择 remoteODA，缺资源时[下载运行库](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/Anisette/AnisetteDataManager.swift#L566-L687)，[默认元数据源](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/AppConstants.swift#L68) 属第三方。计算仍在设备上。Arca 不采用这个下载环节。
- [AnisetteKit](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Package.swift) 固定 SideStore 使用的修订，Swift 6，包声明 iOS 15 起。[Unicorn](https://github.com/mahee96/unicorn/blob/a53ddc9ac6d65b24936d4a37917333fcd816cfd0/build_xcframework.sh) 为 iPhone arm64 和模拟器启用 TCI 软件解释器。原型不申请 JIT 或其他特殊权限，测试目标 iOS 16 不决定产品最低版本。
- [构造函数](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/AnisetteClient.swift#L71-L110) 在 iOS 选择 Unicorn。[所需文件](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/Constants.swift#L49-L54) 为 libstoreservicescore.so 和 libCoreADI.so，包未附带。[原生层](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Native/anisette_core_uc.cpp#L73-L83) 需要实际运行库。文件存在性检查不能验证内容。[首次初始化](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/AnisetteClient.swift#L136-L272) 仍需 Apple 官方服务。

## 其他路径

[AltStore](https://github.com/altstoreio/AltStore/blob/56854e66fef2eac32dad88dcbad1dc131d430e60/AltStore/Operations/FetchAnisetteDataOperation.swift#L35-L69)（AGPL-3.0）向服务器取数据，[AltSign](https://github.com/rileytestut/AltSign/blob/790b9ccdaf2cec831689395c527e80f1f2838041/AltSign/Sources/ALTAppleAPI+Authentication.swift#L31-L69) 消费已有数据。[SideInstaller](https://github.com/FrizzleM/SideInstaller/blob/ea834582793324b6e8feb265667f41ca6c1e62d6/rust-core/src/apple_session.rs#L261-L270)（定制许可）调用远端 V3。[swift-anisette](https://github.com/KishanBagaria/swift-anisette/blob/e38c9be29fabf074c485d2ab185a42bd4074f06b/Sources/Anisette/API/Anisette.swift)（MIT）提供桌面本地路径，未证明 stock iOS 可用。上述路径均未引入。

## 静态资源实测 · 2026-12-14

1. [SideStore 默认清单](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/AppConstants.swift#L98) 当次响应无 oda 字段，走备用静态 JSON。SideSign 支持内嵌 Base64 ZIP 或下载链接。在 iOS Application Support 下分目录缓存，非强制更新时先检查文件是否存在。[固定版 631–646 行](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/Anisette/AnisetteDataManager.swift#L631-L646) 遇到 SHA-256 不符仍继续解包。当次备用源声明 9d412b76…，解码 ZIP 实测 a2f9aeef…，原因未知，不采用。
2. [Apple Music Android 官方 APK](https://apps.mzstatic.com/content/android-apple-music-apk/applemusic.apk) 为 142139820 字节。Linux 用 Debian apksig 35.0.2-1 验证 APK v2 签名有效，签名证书 SHA-256 为 `88ba590ec2e1ea33c4458daf59489faee2cef297a9b4071e18cf82ef531100aa`。签名一致性不能单独证明授权。两个目标都是 ELF64 AArch64。与备用 ZIP 对照，libstoreservicescore.so 完全相同，libCoreADI.so 大小及摘要不同，无法证实备用包确切来源或版本兼容。
3. [实验](../../Research/LocalAnisette/Resources.swift) 只连固定 Apple HTTPS 地址，拒绝跳转。先匹配整包长度和 SHA-256，再仅提取两个唯一的 arm64-v8a 条目，限长并验证 CRC 和独立 SHA-256。临时目录校验后移入按版本摘要命名的受保护沙盒缓存。重启重新校验，缓存被系统清理需重新下载。上游资源变化必须重新核验签名和摘要，不自动接受新版本。仓库和构建产物均不带 APK 或运行库。
4. 构造客户端只验证文件存在。[上游原生入口](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Native/anisette_core_uc.cpp#L70-L100) 在首次初始化或生成时才加载两库、重定位并执行构造函数。未证明新版库实际可运行。SideStore 首次向 Apple 初始化，在内存处理并将敏感记录存钥匙串，后续本地复用。Arca 实验没有调用该阶段。

## 尚未通过

[Apple 开发协议](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/#b331) 限制下载执行代码，对解释代码有条件例外。尚未确定此场景适用性，也未从 [Apple 服务条款](https://www.apple.com/legal/internet-services/itunes/us/terms.html) 确认 Android 组件独立执行或再分发许可。不能把通用 App Store EULA 直接当作该 APK 的特定授权。[AnisetteKit 作者说明](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/README.md) 对链接分发要求 AGPL 开源，未授予 Apple 库权利。

核实执行及分发条件后，仍须验证本地生成、仅 Apple 初始化、敏感日志关闭、钥匙串复用、失效与更新。免费签名及 iOS 27.0.1 真机 UNVERIFIED。[实验记录](../TEST_RESULTS.md#p04-a2)。

## 零第三方服务器方案评审

**暂不定型。** 仅保留 Apple CDN + 本地计算作实验候选。SideStore 本地模式本身使用上述固定版本 AnisetteKit。独立接入减少 UI、配置和远程回退依赖，无法消除同一运行库的兼容风险。

|路线|免费账户、稳定性与安全|性能、体积、维护及许可|
|---|---|---|
|AnisetteKit + Apple APK|本地处理，第三方计算为零。免费账户与 iOS 27.0.1 未证实，初次初始化和登录均可能被拒|SPM 引入 TCI，无需 JIT。上游多平台 XCFramework 压缩包 9,064,475 字节，资源冷下载 142 MB，双库 4,181,072 字节。解释执行时间、内存峰值、最终 IPA 增量未测。更新需重验摘要与许可|
|SideStore 全套本地管理|同一内核，默认资源信任和更新策略不满足本项目要求|额外管理逻辑与配置维护。复用设计，不集成整套应用|
|系统 AuthKit / 系统账户|未找到向普通应用开放的开发者会话授权 API 或免费签名授权依据。排除非公开接口及系统凭据读取|无可测路径，私有接口升级风险高。[Apple 协议](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/#a331) 要求使用文档化 API|
|Sign in with Apple / 网页授权|[身份认证](https://developer.apple.com/documentation/authenticationservices/asauthorizationappleidprovider) 面向自己的应用。[能力表](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) 免费 Apple Developer 栏未列该能力。[网页会话](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession) 仅承载授权流程，未见可授予 Personal Team 签名服务的公开 scope|系统组件轻量，维护低，无需解释器。[网页配置](https://developer.apple.com/help/account/capabilities/configure-sign-in-with-apple-for-the-web/) 要求关联主 App ID。禁止抓取网页 Cookie|
|App Store Connect API|[账户持有人申请](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/) 和 API 密钥模式，不能覆盖 [Xcode 管理的 Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account)|官方接口维护较低，无额外模拟器，密钥管理另需评估|
|[swift-anisette](https://github.com/KishanBagaria/swift-anisette/blob/e38c9be29fabf074c485d2ab185a42bd4074f06b/README.md)|MIT，维护者明确不支持 iOS|依赖桌面虚拟化或模拟和系统镜像资源，移植成本高|

**风险证据**。[ap 报告](https://github.com/hpidcock/ap/blob/e690795d17446ddabe348f890c130a2280900430/README.md#L34-L52) 与 [10 月 15 日切换提交](https://github.com/hpidcock/ap/commit/59e006bb77be97678ad56be9b4bcf158a729fdd4) 适用于 Linux iCloud 钥匙串。作者也列出 503 的其他原因。SideStore 有 [10 月设备端成功个案](https://github.com/SideStore/SideStore/issues/1652#issuecomment-6187393721)、[11 月初始化 401](https://github.com/SideStore/SideStore/issues/1745#issuecomment-7065875033) 和 [本地初始化错误](https://github.com/SideStore/SideStore/issues/1765)。缺少同一版本、同一免费团队、新旧初始化状态一致的对照。未证实 Apple 全面封禁，也没有 Arca 获准的证据。不得伪装平台或尝试规避服务拒绝。

**分发风险**。[上游问题 #1](https://github.com/mahee96/AnisetteKit/issues/1) 仍未解决。已核对 [AArch64 构建清单](https://github.com/mahee96/unicorn/blob/a53ddc9ac6d65b24936d4a37917333fcd816cfd0/CMakeLists.txt#L622-L645) 引用 [GPL v2 文件](https://github.com/mahee96/unicorn/blob/a53ddc9ac6d65b24936d4a37917333fcd816cfd0/qemu/target/arm/neon_helper.c#L1-L8)，文件头未见更高版本选项。与 AGPLv3 组合分发需澄清或另获授权。暂不发包。
