# P04-A · 本地 Anisette 可行性

**BLOCKED**。可编译性与可生成有效数据分别验收。当前没有核实两个 ADI 运行库的 Apple 官方获取渠道、使用许可和完整性依据。这个结论仅限下列固定版本。

## 运行依赖

- SideStore（AGPL-3.0）[认证入口](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Auth/AuthManager.swift#L99-L118) 经 [提供方](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Anisette/AnisetteProvider.swift#L14-L19) 选择本地分支。[本地管理器](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Anisette/OnDeviceAnisetteManager.swift#L46-L79) 取钥匙串记录、内存初始化、回存新记录。[SideSign](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/Anisette/AnisetteDataManager.swift#L483-L505) 支持传入本地目录。SideStore 选择 remoteODA，缺资源时[下载运行库](https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/Anisette/AnisetteDataManager.swift#L566-L687)，[默认元数据源](https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/AppConstants.swift#L68) 属第三方。计算仍在设备上。Arca 不采用这个下载环节。
- [AnisetteKit](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Package.swift) 固定 SideStore 使用的修订，Swift 6，包声明 iOS 15 起。[Unicorn](https://github.com/mahee96/unicorn/blob/a53ddc9ac6d65b24936d4a37917333fcd816cfd0/build_xcframework.sh) 为 iPhone arm64 和模拟器启用 TCI 软件解释器。原型不申请 JIT 或其他特殊权限，测试目标 iOS 16 不决定产品最低版本。
- [构造函数](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/AnisetteClient.swift#L71-L110) 在 iOS 选择 Unicorn。[所需文件](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/Constants.swift#L49-L54) 为 libstoreservicescore.so 和 libCoreADI.so，包未附带。[原生层](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Native/anisette_core_uc.cpp#L73-L83) 需要实际运行库。文件存在性检查不能验证内容。[首次初始化](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/AnisetteClient.swift#L136-L272) 仍需 Apple 官方服务。

## 其他路径

[AltStore](https://github.com/altstoreio/AltStore/blob/56854e66fef2eac32dad88dcbad1dc131d430e60/AltStore/Operations/FetchAnisetteDataOperation.swift#L35-L69)（AGPL-3.0）向服务器取数据，[AltSign](https://github.com/rileytestut/AltSign/blob/790b9ccdaf2cec831689395c527e80f1f2838041/AltSign/Sources/ALTAppleAPI+Authentication.swift#L31-L69) 消费已有数据。[SideInstaller](https://github.com/FrizzleM/SideInstaller/blob/ea834582793324b6e8feb265667f41ca6c1e62d6/rust-core/src/apple_session.rs#L261-L270)（定制许可）调用远端 V3。[swift-anisette](https://github.com/KishanBagaria/swift-anisette/blob/e38c9be29fabf074c485d2ab185a42bd4074f06b/Sources/Anisette/API/Anisette.swift)（MIT）提供桌面本地路径，未证明 stock iOS 可用。上述路径均未引入。

## 解锁条件

仅在运行库来源、许可及版本签名可核实时继续。更新须验证完整性，拒绝未授权来源及重定向。使用内存初始化和仅本机钥匙串，验证重启、失效、删除、更新及失败回滚，全程禁止敏感日志。免费签名、iOS 27.0.1 和真实生成均 UNVERIFIED。见 [实验记录](../TEST_RESULTS.md#p04-a)。
