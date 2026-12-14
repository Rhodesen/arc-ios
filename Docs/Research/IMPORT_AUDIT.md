# D9 配对文件导入审计 · 2026-12-14

**结论：真机导入仍失败，P03-A-IMPORT 为 BLOCKED。** D9 的 4/4 仅覆盖独立测试来源逐份写入的合成文件。此前“全部门禁通过”表述过宽。真机反馈只确认无法导入，没有本次回调、已签包或系统事件证据，不能套用 D6 的失败位置。此轮只审计，不改应用，不构建。

## 1. 源码证据及逐段对照

本次重新从 GitHub 按提交读取下表所引文件。上游源文件不进入本仓库。下表所用行号仅对应链接固定版本。

- A 为 [Arca D9 Lab.swift][A]，提交 c3e9ae9。构建与集成测试 14163e2 的应用及模块无差异。
- S 为 [SideStore 0.7.0-alpha][S]，提交 6032424。另查 [develop 的 UIKit 入口][SD]，提交 6133825。发布版与开发版入口不同。
- I 为 [SideInstaller v2.5.0][I]，提交 e68ed76。已逐字节比对 main ea83458 的 ContentView、PairingView、Engine 和 Info.plist，与该发布版相同。

| 环节 | A | S | I | 审计判断 |
|---|---|---|---|---|
| 按钮到展示 | 104、294–314，根控制器直接 present | S 79–107，警告框操作后由传入 VC 展示 | [PairingView 39–45][IP] 用 sheet 包装 UIKit，另有 I 106–115，IPA 与配对入口分别配置 | 不能把 IPA 过滤器问题直接套给 Arca |
| 类型 | 304，UTType.item，单选，无后缀检查 | S 99–104，动态枚举 plist、mobiledevicepairing、XML；开发版[常量 165][SC] 还含 mobiledevicepair，管理器 23–26 | I 1644–1655、1673–1681，mobiledevicepairing、propertyList、xml，显示后缀 | A 允许范围更宽，可能让无关文件可选。静态代码没有“只接受 IPA”逻辑 |
| 模式 | 304，asCopy 为真 | S 102 默认打开原件 | I 1674–1675 明确复制 | I 1658–1663 的 iOS 27 注释针对 SwiftUI fileImporter。D9 已用 UIKit 复制，不能把相同操作当成新修复 |
| 代理寿命 | 11–15、35、305–312，window 持有根控制器，activePicker 强持有 picker，代理为根控制器 | S 14、103、145–177，单例为代理 | I 1669–1700，代表对象的 Coordinator 持有闭包，取消传空数组 | 没有证据表明 D9 根控制器提前释放。持有 picker 不能保证提供器返回 URL |
| 返回和退出 | 317–367，60 秒提示；交互关闭、取消和收到 URL 均清 activePicker。过期回调被拒绝 | S 145–177 显式 dismiss；SD 159–198 在读后处理协议差异 | I 1692–1699 转交 URL，未在该方法手工关闭 | A 先收到关闭再收到文件时可能误分类。只有出现“忽略过期选择”才能证实该分支；定时器不能感知文件点击 |
| 沙盒读写 | 369–380、425–440，仅读临时目录普通文件，先校验父路径，读后立即删除 | S 147–164 开启作用域、读取、UTF-8 转换、释放；[开发版管理器 160–175][SM] 另有编码回退 | [Engine 3153–3175、3494–3498][IE] 作用域内读，1943–1949 仅在清理时限定临时目录 | A 将“可删除”作为“可读取”前提。合法但非预期路径会被当成权限不足；删除失败会遮盖原始读取错误。两者都在 URL 回调之后 |
| 解析与保存 | [RecordKind 13–32、67–101][AR] 限 128 KiB、XML/二进制字典、结构分类；A 381–394、442–455 设备本机钥匙串写入后回读 | S 157–165 转文本，SD 170–190 先检查后选择协议 | IE 3157–3173 读取后分类、采纳 | A 拒绝任何键名含 version 的字典，真实兼容性不明。不能把格式拒绝算作未触发回调。未校验真实设备身份 |

开发分支另有 [SwiftUI 管理页][SV] 第 52–56 行走 fileImporter，经 [ViewModel][VM] 78–107 检查。引用 SideStore 时要说明具体路径。

## 2. 包、重签与权限

重新检查已有 D9 未签名 IPA，未构建。SHA-256 为 527342afb87dcb69929130cb47324d00e800211e076d67840edc8c287947e257，92,533 字节，arm64 iPhone，包内无描述文件及签名。不能从未签包反推重签后的最终权限。

| 项目 | 声明及签名证据 |
|---|---|
| Arca | [工程 27–49][AP] 自动签名设置，[打包脚本 9–13][AB] 关闭签名。实包 org.example.ArcaTransportLab，构建号 10，未见 CFBundleDocumentTypes、UTImported/ExportedTypeDeclarations、UIFileSharingEnabled、LSSupportsOpeningDocumentsInPlace、场景清单、分享扩展或自定义签名权限。没有 application open URL 入口。 |
| SideStore develop | [Info.plist 9–27、87、242、295–312][SP] 文档打开声明为 IPA，自定义配对类型导入两种扩展；[AppDelegate 332–342][SA] 只放行 ipa 文件。启用文件共享及原地打开。[Build.xcconfig 12–15][SB] 默认 [Free 权限][SF] 带应用组，允许覆盖，完整版另有通知和内存权限。 |
| SideInstaller | [Info.plist 13–41、72、93、141–166][IPList] 注册 IPA、专用配对类型、文件共享和原地打开；配对类型后缀 mobiledevicepairing。[工程 21–44][IY] 自动签名，应用未指定自定义权限文件。[构建脚本 109–115][IB] 关闭签名。[App 61–74][IA] 接收文件 URL 并按 mobiledevicepairing 或 plist 分派；代码能分派不等于在所有 plist 菜单中注册。 |

- [Apple 文档选择器][Picker] 由系统代理用户选择。[复制参数][Copy] 与[回调契约][Callback]说明导入副本为临时文件，未承诺所有来源都符合 Arca 的目录字符串判定。打开外部原件时须限定作用域并协调访问。文档类型用于[声明可处理的文档][Types]；[文件共享][Share]与[原地打开][Place]不能作为普通 plist 选择的授权补丁。不要为此暴露 Documents、增加 App Group、iCloud 或其他权限。
- [Apple TN3125][Sign] 区分描述文件允许的权限与签名实际声明。[钥匙串访问组][Key] 受签名身份影响。重签可能改变应用标识和默认访问组，使旧记录不可见或写入失败。这类问题发生在读写钥匙串时。模拟器没有覆盖第三方重签、安装注册、真实文件提供器、受管理文档边界和用户原有容器。
- [WQFiles 对照记录][WQ] 同一设备 iOS 27.2.1 更换安装链路后，原地打开回调发生变化，复制模式两边都能用。安装工具和签名身份没有严格独立控制。不能据此断言 iOS 27.0.1 上 D9 的复制模式因重签失败。未在 [iOS 27 发布说明][OS] 找到可直接匹配此症状的条目。
- 审计缺口为实际签名后的应用标识、授权匹配状态、文档声明差异以及失败发生在哪个边界。后续只在受控设备本地比较构建前后元数据，记录布尔差异和固定错误分类，不上传签名包、真实标识、描述文件、配对文件或原始日志。本次不要求用户参与。

## 3. 既往实验证据及误判

1. [49172314457][Fail] 两次点击文本项后，LocalStorageFileProvider 不能解析 did=3，documentURLFromItemID 返回 NSFileProviderErrorDomain -1005，选择器仍显示。该次失败卡在系统取得 URL 前。[Apple noSuchItem][Missing] 表示指定项目不存在，不等于用户删除了文件。
2. [49174809533][Multi] 独立来源两个文件并存，plist 成功两次，文本失败两次。[49176190871][One] 改为一次一个样本，原子写入并移除另一文件后 4/4。改变了写入策略、文件数量和来源启动时序，不能把结果归因于其中单一变量。
3. [D9 集成 49186353821][Lab] 确实点了系统网格，检查回调后的文件名、字节数、显示内容、错误或回读，以及文件项消失。两次为同一个 289 字节合成 XML，两次为同一个 16 字节无效文本。通过日志也有 -1005，但位置是更新上次打开时间，不能单看错误码。独立基线另做逐字节比对，集成断言不等同于取得四份有效真实记录。
4. [夹具来源 16–25][Fixture] 每次只保留当前文件；[脚本 8–48、56–64][UI] 靠英文 bytes、固定图标坐标和等待布局稳定，切换文件时重新激活来源；[工程生成脚本][CI] 给模拟器临时项目添加 UI 测试目标。未覆盖中文系统真实目录、多文件切换、第三方签名、iCloud、其他提供器和真机版本。上一次不该把这个条件下的通过扩大为用户路径已通过。

## 4. 变更审查与建议清理

| 提交 | 变化 | 后续处置，未执行 |
|---|---|---|
| D1 aab2551、D2 7d466ce | 网络诊断，无配对导入 | 不动 |
| D3 dc756dd、D4 64031f7 | 首次导入、移除弹窗再强制全屏 | 两项旧展示方式已撤，不恢复 |
| D5 1e197db、D6 a9a6d79 | 缩窄类型、显示扩展、手动关闭 | 旧代码已替换，不能处理无回调 |
| D7 8bc47de、D8 5d9b0b8 | 复制模式、原地多选、诊断与协调 | 不反复切模式。保留分段结果；D8 遗留 checkCloud 未接入 D9，不再当作实际云端测试 |
| D9 c3e9ae9 | 单选复制，限长读取、清副本、后台解析 | 分离读与删的错误；移除重复关闭状态、无依据版本子串过滤前先做格式回归。清理测试中依赖源码文本截取的存储目标，保留可回放基线 |

## 5. 最小修复提案和新门禁

1. 先固定同目录多文件、另一来源、真实文件交接和既有单文件对照。不得删除邻近文件来取得通过。按一次选择区分未返回 URL、关闭先于回调、拒绝访问、解析与存储。单文件绿灯不能覆盖多文件失败。
2. 优先增加独立的“文件 → 打开方式”入口，先支持已有配对扩展与系统属性列表类型，声明为备用处理程序。D9 没有 SceneDelegate，须验证 UIApplicationDelegate 冷启动、运行中、重复交付去重及取消。只接收用户明确选择的本地文件 URL，确认后再替换，拒绝网络链接，禁止按后缀直接信任。打开方式能绕过应用内 picker，但仍可能受系统提供器影响。
3. 两个入口共用限长读取、结构识别与本机存储。仅对系统授权且来源明确的 URL 启用作用域和文件协调；只清理可证明归应用所有的临时副本，不删除原件。拒绝目录、符号链接、超限文件。保留诊断但不显示或复制真实文件名到日志。不得放宽为任意路径读取。
4. 分享扩展需独立 target、签名及受控交接，第三方重签可能移除扩展或共享组。暂不采用。不得把敏感数据放入剪贴板、URL 查询、共享 Documents 或远程服务。
5. [SideStore 许可][SL] 为 AGPL-3.0，需先审查组合分发与对应源代码义务。[SideInstaller 许可][IL] 第 2–4 节允许有条件的非商业学习、修改与源码分发，要求归属，未明确覆盖本项目衍生 IPA 分发。未直接复制代码。优先使用 Apple API 独立实现。此审计后再决定修改范围。

[A]: https://github.com/Rhodesen/arc-ios/blob/c3e9ae91840ef873dff7ddddf8e64ada23b48e42/Research/TransportPrototype/Lab.swift
[AR]: https://github.com/Rhodesen/arc-ios/blob/c3e9ae91840ef873dff7ddddf8e64ada23b48e42/Modules/TransportKit/RecordKind.swift
[AP]: https://github.com/Rhodesen/arc-ios/blob/c3e9ae91840ef873dff7ddddf8e64ada23b48e42/Research/TransportPrototype/TransportLab.xcodeproj/project.pbxproj
[AB]: https://github.com/Rhodesen/arc-ios/blob/c3e9ae91840ef873dff7ddddf8e64ada23b48e42/Research/TransportPrototype/package-mac.sh
[S]: https://github.com/SideStore/SideStore/blob/6032424a0e56c1c319762e786099bdd9186a238b/SideStore/Core/Pairing/PairingFileManager.swift#L77-L177
[I]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/ios-app/ContentView.swift#L1644-L1701
[SD]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Views/Settings/Advanced/PairingFile/PairingViewController.swift
[SC]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/AppConstants.swift
[SM]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Core/Pairing/PairingFileManager.swift
[SV]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Views/Settings/Advanced/PairingFile/PairingFileManagementView.swift
[VM]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/SideStore/Views/Settings/Advanced/PairingFile/PairingFileManagementViewModel.swift
[SP]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/AltStore/Info.plist
[SA]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/AltStore/AppDelegate.swift
[SB]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/Build.xcconfig
[SF]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/AltStore/AltStoreFree.entitlements
[SL]: https://github.com/SideStore/SideStore/blob/613382511840fe3a8bcbb604eeb16edee492ce8e/LICENSE
[IP]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/ios-app/PairingView.swift
[IE]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/ios-app/Engine.swift
[IPList]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/ios-app/Info.plist
[IY]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/project.yml
[IB]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/scripts/build-ipa.sh
[IA]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/ios-app/SideInstallerApp.swift
[IL]: https://github.com/FrizzleM/SideInstaller/blob/e68ed7667c6cb4ef09fc5a1e82df02405e87206e/LICENSE.md
[Fixture]: https://github.com/Rhodesen/arc-ios/blob/14163e21060617fe35801135222f8b2b80d14eb6/CI/Picker/FixtureExport.swift
[UI]: https://github.com/Rhodesen/arc-ios/blob/14163e21060617fe35801135222f8b2b80d14eb6/CI/Picker/PickerTests.swift
[CI]: https://github.com/Rhodesen/arc-ios/blob/14163e21060617fe35801135222f8b2b80d14eb6/CI/Picker/project.rb
[Picker]: https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller
[Copy]: https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller/init(foropeningcontenttypes:ascopy:)
[Callback]: https://developer.apple.com/documentation/uikit/uidocumentpickerdelegate/documentpicker(_:didpickdocumentsat:)
[Types]: https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundledocumenttypes
[Share]: https://developer.apple.com/documentation/bundleresources/information-property-list/uifilesharingenabled
[Place]: https://developer.apple.com/documentation/bundleresources/information-property-list/lssupportsopeningdocumentsinplace
[Sign]: https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles
[Key]: https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps
[OS]: https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes
[Missing]: https://developer.apple.com/documentation/fileprovider/nsfileprovidererror/code/nosuchitem
[Fail]: https://github.com/Rhodesen/arc-ios/actions/runs/49172314457
[Multi]: https://github.com/Rhodesen/arc-ios/actions/runs/49174809533
[One]: https://github.com/Rhodesen/arc-ios/actions/runs/49176190871
[Lab]: https://github.com/Rhodesen/arc-ios/actions/runs/49186353821
[WQ]: https://github.com/kolbicz/WQFiles/issues/72#issuecomment-7273954867
