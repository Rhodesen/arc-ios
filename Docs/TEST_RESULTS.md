## PHASE0B-01 · 2026-12-18（SideStore 对齐核心加固本地离线验证）

- 本机 Linux（x86_64，Python 3.13.5，OpenSSL）：
  - `bash Tests/Phase0A/run_phase0a_gate.sh`：**22/22 PASS（1.086s）**，新增 `test_a4`（零 `misagent` 写入/删除残留核验）与 `test_a5`（全部 9 项 SideStore 对齐加固回归不变量核验）。
  - `bash -n Tests/Phase0A/run_macos_rust_tests.sh`：**PASS**（Gate 2/2 已升级为对补丁后 P06 生产引擎运行完整 `cargo test --offline --lib` + 不受信任 localhost TLS 拒绝校验）。
  - `python3 -m py_compile ArcaApp/Engine/patch_engine.py`：**PASS**。
  - 冻结核心复核：`git diff --stat` 确认 `Research/` 与 `Modules/` 零改动。
- Apple Silicon Mac mini 实机工具链验证（Xcode 27.3 `27C47` / `iPhoneOS 27.3` SDK / `rustc 1.100.1`）：
  - `bash Tests/Phase0A/run_phase0a_gate.sh --require-swift`：**Python 22/22 PASS（0.596s）**、**Swift 5 参考契约 `ALL PASSED`**、**D13 `TransportKit` XCTest 18/18 PASS（11.14s 编译）**。
  - `bash Tests/Phase0A/run_macos_rust_tests.sh`：**冻结核心 `arca_rp` 7/7 + 根 crate 27/27 + TLS 拒绝 PASS**；**补丁 P06 生产引擎 `arca_rp` 9/9 + 根 crate 27/27 + TLS 拒绝 PASS（53s）**。
  - `bash ArcaApp/build-integrated-ipa.sh`（2m15s）：Integrated & Standalone Swift 严格 `arm64-apple-ios16.0` 类型检查双 PASS、OpenSSL 3.5.10 + zsign + Rust `aarch64-apple-ios` + `AppIntents` 元数据 + `Assets.car` + ZIP 校验全通；产出未签名 IPA `5,594,281` 字节（5.3 MB），SHA-256：`4bd5a8bdc6afd22532eec9c211e56899b873523394a05539df6e8d4bab96655d`（已存至编译机 `~/Builder/output/Arca-latest.ipa`）。
- GitHub 远程推送与真机 iPhone 验收：**尚未执行（UNVERIFIED）**，等待用户装机验证后再推送。

## PHASE0A-01 · 2026-12-18（Phase 0A+ 离线测试与 CI 实测记录）

- 本机 Linux（x86_64，Python 3.13.5，OpenSSL）：
  - `bash -n Tests/Phase0A/run_phase0a_gate.sh && bash -n Tests/Phase0A/run_macos_rust_tests.sh`：**PASS**
  - `bash Tests/Phase0A/run_phase0a_gate.sh`：**21/21 PASS（0.867s）**，其中 6 项为 `1317a40` 生产源码基线检查（含 `p06_install.rs` `rc=17` 双源实证与 `adapt.py:18` 复现），15 项为参考契约模型测试（与 Swift 1:1 同步覆盖全部 15 类对抗反例；**参考模型 PASS 不等同于当前生产代码安全**）。
  - `.github/workflows/ci-test-gate.yml` & `.github/workflows/arca-integrated.yml`：`YAML_PARSE_OK`。
- GitHub Actions（`ci-test-gate.yml`）：
  - 首次运行 [Run 50337542595](https://github.com/Rhodesen/arc-ios/actions/runs/50337542595)（提交 `21b38b8b`）：`phase0a-linux-gate`（`ubuntu-latest`）通过；`macos-offline-tests`（`macos-15` arm64）因 GitHub 托管池容量排队超时被取消（`The job was not acquired by Runner of type hosted even after multiple attempts`）。
  - 调整 `ci-test-gate.yml` 默认 macOS 离线 runner 为标准 `macos-15-intel`（保留 `macos-15`/`macos-26` 可选）后，[Run 50345228354](https://github.com/Rhodesen/arc-ios/actions/runs/50345228354)（提交 `e5d59924`）**全绿通过**：
    - `phase0a-linux-gate`（[Job 155307951775](https://github.com/Rhodesen/arc-ios/actions/runs/50345228354/job/155307951775)）：Python + OpenSSL 21/21 PASS。
    - `macos-offline-tests`（[Job 155308654362](https://github.com/Rhodesen/arc-ios/actions/runs/50345228354/job/155308654362)，`macos-15-intel`）：
      - Python + OpenSSL 基线与契约：21/21 PASS（2.555s）；
      - Swift 5 参考契约（`Phase0ASwiftTests.swift`）：`ALL PASSED`；
      - D13 `TransportKit` 真实生产 XCTest（`Tests/local.py`）：18/18 PASS，0 失败（3.476s）；
      - 冻结核心引擎 Rust 离线单测（`generate.py`）：`arca_rp` 7/7 PASS，根 crate P04/P05 27/27 PASS + 不受信任 localhost TLS 拒绝 PASS；
      - 实际补丁 P06 生产引擎（`generate.py + patch_engine.py`）：`arca_rp`（含 `p06_install.rs` + P06 `idevice` features）7/7 PASS，根 crate `cargo check --offline --lib`（含 `arca_p6_*` FFI）PASS。
  - 真机验证仍为 `UNVERIFIED`（留待 Phase 0D）；参考模型 PASS 不等同于当前 `1317a40` 生产逻辑安全。

## L10N-01

原有两个标题写死英文，六条中文资源保留 App ID。检查中文资源值及两种语言的格式符。无 Xcode，待真机验证窄屏和大字号显示。

## SET-04

Linux 14 项源码与文案检查由 11 项失败转为全部通过。Swift 语法解析未见新增错误，原引擎文件两处 nonisolated(unsafe) 不受解析器支持。未运行 Xcode 构建或设备测试，未执行清理、安装或重置。

待测：各组导航与大字号，启动页及外部打开 IPA，服务器选项和触觉开关，下载无数据超时，签名账户写入确认、重复安装阻止、已有托管应用更新与新安装选择，清理仅限前次会话超过 24 小时的临时下载，重置仅限通用偏好。

## SET-03

Linux 基线六项失败，调整后十项源码检查通过（首页、独立隐私页、诊断标题、记录、进度、关于去重、许可、预览及中英文键）。两个 Swift 文件语法解析无错误。无 Xcode，尚待编译和真机验证。

待测：三入口往返、配对状态刷新、未登录与检测中禁用、手动验证结果、历史空态与非空、预览切换、深浅色和大字号。

## SET-02

Linux 源码检查：调整前六项失败，调整后分组、首页精简、关于入口、版本、诊断、隐私、许可、技术标签、中英文键共十项通过。Swift 语法解析无错误。无 Xcode，未编译。

待验证：正式版和预览版导航、缺少图标或许可时的布局、大字号、横屏和浅深外观。

## AUTO-UI-01

Linux 源码基线：主设置、分层、指引、开关独立、新默认值和历史共八项未通过。修改后上述八项及兼容读取、补签、试跑、中英文键共十三项检查通过。Swift 语法解析通过，无 Xcode，未运行 iOS 构建与真机验收。

待测：旧版偏好升级，首次默认，关闭后调整天数，1 天和 6 天边界，所有应用与排除项，拒绝通知，断网延后，试跑后重启查看历史，浅深色及大字号。

## PAIR-UI-01

Linux 源码检查八项由失败转为通过，覆盖启动通知、忙闲切换、结果保留、重试、进度、触控高度、辅助播报与取消定时隐藏。中英文键完整，Swift 语法解析通过。无 Xcode，未验证编译和真机。

待验证：未配对引导，已连接时断开回环再测试，失败后恢复并重试，快速连点，记录读取失败，编辑端点，大字号、VoiceOver 和浅深外观。

## LIB-02 / SET-01

Linux 源码基线九项失败，修改后九项通过。检查旧路径、快照、占位图、异步解码、预加载、行复用、服务器摘要、局部更新、滚动延迟。Swift 语法解析与原版对比无新增错误，解析器不支持原有两处 nonisolated(unsafe)。无 Xcode，未编译或测帧。

待真机：保留数据覆盖升级后断网启动，核对有缓存及缺失图标；快速滚动及同时刷新不串图；设置页滑动中触发状态变化，停下后检查账户、配对及提醒状态，比较 Instruments 卡顿记录。

## LIB-01 · 资源库下拉刷新

Linux 源码检查基线：事件一致性、震动前防重两项失败。修复后以上两项及单一请求入口、拖拽时延后收起、无手动距离阈值共五项源码检查通过。未运行 Xcode 构建。

iOS 待验证：对照 App IDs，轻拉回弹无请求，正常下拉仅刷新一次，读取中再拉无额外震动，空列表及未配对失败后可收起并再次刷新。

# 2026-12-13 · P00 实测

- /workspace 原有 library-files、scratch、shared，根目录无 Git 仓库。新建 Arca，git init -b main 成功。
- Debian 13 x86_64，Git 2.56.1，gh 2.46.0。Git 作者和邮箱已配置。gh auth status 显示 Rhodesen 已登录。
- GitHub API 网络检查 HTTP 200。最初建库请求因集成权限不足返回 403，后经用户确认改用现有公开仓库。
- 未找到 Xcode、Swift、xcodebuild、xcrun 或 idevice_id，无可用 iOS SDK、模拟器和 USB 设备通道。无工程，构建、源码静态分析、单元、集成、模拟器及真机测试未执行。产品能力均 UNVERIFIED。

- 初始提交 74e0769c8334957c0fa70bbda2c4796c104c3a99。文件清单精确匹配 16 项，均非空，文档相对链接有效。P00–P15、D00–D09 顺序完整，8 个任务编号唯一。
- git diff --cached --check、git fsck --full 通过。9 个忽略样例命中，共享工程文件及 Package.resolved 均未忽略。git status -sb 显示 main 干净，git remote 为空。

- 已验证替换前的完整备份。原 main 为 bfff6163e3581dd2ce625c208928bfcb9fb10ab3。公开提交使用 GitHub 隐私邮箱。
- 公开仓库 Rhodesen/arc-ios 的 main 已通过普通推送更新至 390df10，远程与本地哈希一致。当前树仅含 16 个 P00 文件，其他分支未改动。

## 2026-12-13 · P01

- 前置检查通过。GitHub API、上游选定文件和 Apple 文档研究见 RESEARCH.md。对照 SideStore 两个版本的子模块指针，确认存在差异。旧版代理讨论只作线索。未取得客户端商店二进制验证。
- 只做文档与证据检查。无应用目标，未运行构建、代码静态分析、单元、集成、模拟器或真机测试。NET-T01 至 NET-T12 均 UNVERIFIED。未使用真实账户凭据、证书或配对文件。
- origin 仍为公开仓库，私人推送未执行。
- 仓库根目录复核通过。11 个 Markdown 变更，17 个固定研究快照，GitHub API 核对 39 个固定文件路径，文档相对链接、12 个用例编号、常见敏感标记及 git diff --cached --check 均通过。路径存在不代表已完整审计。

## P02-A · 2026-12-13

Linux x86_64，外置 Swift 6.1.2，Python 标准库。无 Xcode、xcodebuild、xcrun、iOS SDK、模拟器、签名或 USB 真机环境。首次 swift test 因无实现目标失败。增加异常帧后发现宽松解析接收三种错误，改用严格 XML 校验。运行 python3 Tests/local.py 生成临时本机服务，最终 XCTest 9 项通过，零跳过。以下均为 UNIT_TEST_PASSED 范围，预期见 TEST_PLAN。

- NET-T01、05、PROXY-T01、05、06 逻辑：空候选、已有优先、手动回退、去重、并发合并与上限符合预期。没有 VPN 控制操作。
- NET-T02、06、07：合成分段响应匹配；HTTP、错误类型、重复键、尾随数据、截断、超长均未匹配。拒绝、应答超时、取消及关闭通过。连接超时仅测错误映射。明确配对错误阻止回退。
- NET-T08、PROXY-T04：模拟失效、过期、后台和并发取消，旧结果丢弃，恢复后可重新测试。无真实切网。
- NET-T09、10：IPv4 和端口边界、固定枚举导出通过，界面复制待验。
- NET-T03、04、11、12，PROXY-T02、03 和所有真实路径均 UNVERIFIED。WG-T01–05、07–10 缺设备和授权测试路径。WG-T06 自建服务绑定不适用，未实现监听，只有错误映射测试。无真实密钥或代理配置。未生成 IPA。

P02-B 准备：Linux swiftc -frontend -parse 检查 Swift 语法，plutil 检查 project.pbxproj 格式。无 Apple 类型检查或链接证据。公开推送暂停，未运行 macOS Actions。提供本机无签名模拟器构建脚本，未在 Mac 执行。

## P02-B/C 回环专项 · Linux x86_64，Swift 6.1.2

先测得二进制类型与配对应答均被拒绝，补充解析后 python3 Tests/local.py 共 11 项 XCTest 通过，零失败零跳过。以下本机证据不代替真机。无 Xcode，手动 macos-15 工作流因暂停推送未执行，无 IPA。

用例 | 预期与实况 | 状态
---|---|---
LOOP-T01 | 空候选与本机拒绝均按预期失败，真实无路径待测 | UNIT_TEST_PASSED
LOOP-T02 | LocalDevVPN 真机 L3，缺设备 | BLOCKED
LOOP-T03 | 日常代理真机 L3，缺设备 | BLOCKED
LOOP-T04 | 有效路径模拟优先通过，未操作 VPN，真机待验 | UNIT_TEST_PASSED
LOOP-T05 | HTTP、截断、错误类型、超长和失败字典未判成功 | UNIT_TEST_PASSED
LOOP-T06 | 自定义回环地址及随机测试端口完成 XML 和二进制往返 | UNIT_TEST_PASSED
LOOP-T07 | 模拟失效，丢弃旧结果，重试通过，真实路径监控待测 | UNIT_TEST_PASSED
LOOP-T08 | 固定字段导出测试通过，手机剪贴板及真实诊断未测 | UNVERIFIED
LOOP-T09 | 个人团队签名运行，缺 Apple 环境 | BLOCKED
LOOP-T10 | 原 9 项与新增 2 项全部通过 | UNIT_TEST_PASSED

actionlint 1.7.12、bash 语法、工程 plist 与 Swift 前端语法检查通过。没有 iOS 类型检查、链接或运行证据。

P02 云构建准备：Linux 复跑 11 项 XCTest，工作流通过 actionlint，打包脚本通过 bash 语法检查。实际 Apple 构建与手机验证分别记录。
首次回归出现测试服务关闭时序竞态，最后一次预期拒绝实际中断。改为接收最后一个测试连接后立即关闭监听。连续三轮各 11 项通过。

2026-12-13：首次云构建修正 lipo 参数顺序，第二次消除生命周期测试固定延时竞态。[第三次运行](https://github.com/Rhodesen/arc-ios/actions/runs/49092530771)使用 macos-15、Xcode 16.4、iOS SDK 18.5，提交 8dfeffa，XCTest 11 项全部通过，真机目标 BUILD_PASSED。runner 校验 Payload、Info.plist、arm64 iOS Mach-O、无签名、文件白名单和隐私标记后上传 Arca-TransportLab-P02.ipa，57836 字节，SHA-256 dfb6193212bab5126d873c78b2e0148d8bc872614b404b1203a22a73913ee773。GitHub API 确认产物存在，云工作区下载受限，未二次解压。尚无设备测试结论。
后续改用 GitHub 连接器下载成功。解压后独立复跑 check-ipa.py，结构、架构、签名状态与 SHA-256 均与 runner 一致。7194aad 纯文档提交未触发构建。
公开仓库清理复核：移除旧分支、17 条旧构建和 22 个旧产物。保留 3 条 Arca 运行记录与 1 个未过期产物。已复验本地 IPA，哈希与云端构建记录相同。

P02-C 首次用户真机反馈：原型可启动，重复 L2 interrupted（4–8 ms），L3 未通过。无阶段数据，无法确定中断源。S1、S5 固定源码及 idevice 49e95846 的 idevice/src/lib.rs 363–374、615–618 确认 XML 请求和四字节大端帧。上游会话分支不能证明本机无配对查询可用。Linux D1 测试 12 项通过，覆盖服务端提前关闭、读完请求后关闭、RST、分段、限长写入和重复路径事件。

D1 aab2551：[macOS 运行](https://github.com/Rhodesen/arc-ios/actions/runs/49093607611) 12 项 XCTest 通过，模拟 EOF 与 RST 可区分。arm64 未签名 IPA 构建号 2，下载复核 67370 字节，SHA-256 44050d0604c2fd3b9ae1874880033f3035a217b5301fe3be9a64f274f7c6b912。手机根因未定。

D1 用户反馈：相同代理下 SideStore 正常，Arca 四次 7–9 ms 均在本地写入完成后 header=0/4 EOF。只确认 L2，无响应可解析，无法定位是代理还是设备关闭。未见提前 shutdown，close 在 exchange 退出时执行。D2 仅增加发送前 150 ms 观察窗口区分提前关闭与写入后空响应，拒绝主动发来的内容，未改请求和 L3 判定。该时长计入总耗时。

D2 7d466ce：[Actions](https://github.com/Rhodesen/arc-ios/actions/runs/49094310408) macOS 及 Linux 各 12 项通过。合成 TCP 服务提前关闭、先发数据、读完请求再关、半帧、重置、显式配对错误与匹配应答已区分。下载复核 arm64 未签名 IPA 68326 字节，构建号 3。L3 真机未通过。

D2 用户真机 4/4 发送前 EOF，未达 L3。D3 Linux Swift 6.1.2，Tests/local.py 执行 14 项 XCTest，0 失败，含两项合成结构测试。钥匙串、真实文件及设备认证 UNVERIFIED。

D3 dc756dd [Actions](https://github.com/Rhodesen/arc-ios/actions/runs/49123164338) Xcode 16.4，14 项通过。下载复检未签名 arm64 iPhone IPA 81434 字节，SHA-256 0344649f4cae6e7e6329eedcd9c510fab506cb35a5c3ae08944663d4ba30e6a6。

D4 Swift 语法检查和 Linux 14 项回归通过，未覆盖 iOS 弹窗交互。

D5 Linux 14 项回归通过，选择器交互未验证。

D6 Linux 14 项回归通过。未覆盖系统选择器。

PAIR-02d [实测](https://github.com/Rhodesen/arc-ios/actions/runs/49144703112) Xcode 16.4 模拟器，D6 未修改。217 字节合成 plist 可点击，点击后 6 秒未出现预期格式提示，仍显示等待系统返回和原文件列表。失败位置在可观察的读取结果之前。未证明真机同因。

D7 Linux 14 项回归通过，临时目录边界另测普通文件、符号链接、目录及外部路径。未验证 iOS 选择交互。

PAIR-02f 模拟器，临时工程，合成 plist 无配对字段。
- [第一轮](https://github.com/Rhodesen/arc-ios/actions/runs/49147296375) 先测 D7 及原地打开均停留，之后最小页两次 plist 回调成功，xml 停留。
- [第二轮](https://github.com/Rhodesen/arc-ios/actions/runs/49149007907) 最小页先测停留。D7、默认选择设置、再次 D7 都显示「已读取 plist，未识别配对格式」，末次最小页也返回。日志 returned 布尔值只检查最小页按钮，Arca 读取依据状态文字。第二轮点击前另等 2 秒。每种模式重新启动应用。
- 两轮均有 NSFileProviderErrorDomain -1005（NoSuchItem），仅统计总数，无法归因具体文件。均有失败，未证实真机同因。不能据此认定重启一定有效。

D8 Linux Swift 17 项通过。含本地文件、空文件、缺失、超限、合成格式、非法输入、模拟写入失败、重复导入和云端下载状态策略。真实 iCloud 未测。

### PAIR-02g D8 · 部分通过
- [真机构建](https://github.com/Rhodesen/arc-ios/actions/runs/49156639296) 5d9b0b8，macOS 17 项通过，下载复检未签名 arm64 IPA 93255 字节，SHA-256 0740d70db08dc9eb6ff05a309a9e9c2ec6e7c6e149e9ea5518f2a226549beb35。
- [独立回调与系统交互](https://github.com/Rhodesen/arc-ios/actions/runs/49161584722) 整体失败。临时测试工程用本地合成 URL 直接调用回调，缺失文件、坏 plist、结构未知、首次及重复保存并回读 5/5 符合 UI 预期。此项未经过系统文件选择。模拟器专用夹具和代码不在 IPA 中。
- 真实系统选择器在模拟器内取消成功。通过系统存储到文件导出后，普通 plist 一次及合成配对结构两次，Open 均可点击，3/3 未观察到文件回调。等待提示出现时代理仍有效。此前直接写模拟器目录也失败。系统日志错误汇总不能绑定到某次点击。iCloud 实际访问、真机和真实授权拒绝未验证。
- 追踪 D3–D7 差异。D3 弹窗嵌套、D4 直接展示、D5 限定类型、D6 在回调内关闭、D7 请求系统副本。均未区分系统等待、代理有效性、协调读取、解析及写入回读。D3 的弱引用在展示路径，D4 后根控制器由窗口持有。先前的 try? 可能掩盖读取失败，但无法解释未进入回调。D8 导入队列独立于网络取消。系统选择器内部点击不对应用公开，25 秒从请求展示开始计时，未返回不能证明用户已选中。

PAIR-02h 基线 49176190871 以独立来源逐份原子写入，4/4 真实选择成功。多文件来源对照 49172314457 两次失败的时间窗出现 URLForItemID → -1005。未将合成环境限制推断为真机结论。

### D9 · PAIR-02h
GitHub macOS 26、Xcode 26.6，iPhone 17 Pro 模拟器。每轮同一被测应用进程，独立来源逐份原子写入合成样本，每份连选两次。系统网格图标实际点击，断言系统文件项消失、回调设置的标签可见及字节数匹配。未直接调用代理。运行编号可在仓库 Actions 中查询。

| 门禁 | 运行 | 结果 |
|---|---|---|
| 独立 UIKit，UTType.item、复制导入 | 49176190871 | 4/4，两个 16 字节样本逐字节相等 |
| 解析 | 49178023359 | 4/4，289 字节 XML 识别，16 字节文本拒绝 |
| 写入和回读 | 49182008950 | 4/4，重复导入成功，无效输入显示解析错误 |
| 实际 Lab 工程 | 49186353821 | 4/4，文件名、回调、字节数、识别与保存结果或正确拒绝，选择器退出 |
| Xcode 16.4 真机目标 | 49183527802 | 17 项回归通过，arm64 未签名，92533 字节。SHA-256 527342afb87dcb69929130cb47324d00e800211e076d67840edc8c287947e257 |

49174809533 多文件并存时出现 URL 解析失败；-1005 也可能只是清理旧文件后更新时间失败，必须结合具体操作。不能据此认定手机同因。49179147722 重复读取一度失败；回调内限长读取并清理副本后重测通过。49183535787 旧断言把应用显示的名称当成仍存在的文件项，已限定为带大小的网格项。最后通过的测试提交 14163e2 对比构建 c3e9ae9 的应用及模块无差异。多文件目录稳定性、iCloud 和 iOS 27 真机仍 UNVERIFIED。

### D10 · P03-A-IMPORT

- [真机目标构建](https://github.com/Rhodesen/arc-ios/actions/runs/49198022164) c745a8c。Swift 测试 Linux 和 macOS 各 18/18。下载复查未签名 arm64 IPA，版本 11，Scene、Viewer、属性列表、XML 和两种配对扩展注册通过。
- [首次集成](https://github.com/Rhodesen/arc-ios/actions/runs/49198030782) 整体失败。应用内 testRealSelection 在五个文件共存时 4/4 通过，合成 plist 连续两次、mobiledevicepairing 保存回读、无效 XML 拒绝。另一用例在来源应用分享菜单没找到目标，未验证系统文件 App。
- iOS 26.5 [冷启动](https://github.com/Rhodesen/arc-ios/actions/runs/49200491446) 列出 Arca，未见确认按钮。[下一次](https://github.com/Rhodesen/arc-ios/actions/runs/49202381085) 前台等待超时。这一系统的外部入口未通过，不能从日志归因到用户设备。
- [文件 App 实测](https://github.com/Rhodesen/arc-ios/actions/runs/49204502416) bfed8f2 改用 macOS 15、Xcode 26.3、iOS 26.2，区分启动等待与权限弹窗，应用源码与打包版一致。初始启动有模拟器报错，最终 testOpenIn 通过。长按 → Open With → Arca，已运行 mobiledevicepairing 和冷启动 plist 分别读到 289 字节、识别 RPPairing、钥匙串保存回读。mobiledevicepair 取消显示未更改。两套 UI 测试均来自独立来源应用的本机目录，不覆盖真实 iCloud、第三方提供器、重签或 iPhone。未验证设备认证。

### D10 真机反馈 · DEVICE_VERIFIED（共享流程）

iOS 27.0.1 + Surge。501 字节 XML 识别 RPPairing，钥匙串写入、回读成功。未指明使用哪一入口，文件 App 和应用内选择器各自仍为 SIMULATOR_VERIFIED，真机归属均 UNVERIFIED。冻结 d10-import-checkpoint。旧 TCP 探测连续七次约 7 ms，均为 L2、发送前 EOF。该路径未读取配对记录，无证据表明凭据失效。

### D11 · 通信回归

Linux Swift 18/18。Rust 以临时生成的密钥测试结构、键对不匹配、目标边界和回环服务 EOF。另在 Linux 提取实际 RPAttempt，以 Swift → C ABI → Rust 直连仅本机虚构服务，4/4。服务观察首帧 RPPairing 及 attemptPairVerify，取消、EOF、格式错误、24 秒超时均未报成功，连接关闭。未用真实记录。没有模拟出真机认证成功。

[Actions D11](https://github.com/Rhodesen/arc-ios/actions/runs/49260276187) b6c7322，Xcode 16.4，Swift 18/18，Rust 2/2。首次构建隐私门禁拦截，随后 ARM runner 容量不足；Intel 主机交叉编译时复检拦截邮箱格式。编译路径映射后，仅按精确摘要放行 ring 公开版权联系信息。最终从 GitHub 下载复查 ZIP、未签名 arm64 iPhone IPA（build 12，914339 字节，SHA-256 f1d31c38e92e5e93900e8a1478d52687e896b027db6732a4d810bc748ef51119）、许可通知、Bonjour 注册及导入声明。对照 D10 导入和存储代码一致。Linux Rust 调试和优化配置各 2/2。D11 真机未执行。

### D12 · 主机证据

没有真机崩溃报告。D10 的 runTest 调用 TransportManager，未链接 Rust；D11 在 GCD 工作队列同步调用 arca_probe。Linux 优化构建 Swift → C ABI → Rust，虚构记录、回环服务，限制调用栈 512 KiB 后 D11 12 次中 4 次 SIGSEGV，栈顶观察到 tokio::time::timeout；8 MiB 为 0/12。D12 使用 8 MiB 独立协议线程、堆上 future 后，相同两组均 0/12 崩溃且正确返回 EOF 失败。不能据此确认 iPhone 闪退原因。

Swift 18/18，Rust debug 和 release 各 4/4，包含小栈三入口回归。外部虚构服务跨语言联测：取消、EOF、异常数据、超时均停止；合法握手通过、空握手拒绝、主动配对才发送 setupManualPairing 且 EOF 不保存。D10 导入及原存储实现比对一致。无真实配对数据参与。LocalDevVPN、Surge、系统配对、只读服务和真机稳定性均 UNVERIFIED。

[GitHub Actions D12](https://github.com/Rhodesen/arc-ios/actions/runs/49266154143) 03b7065，Swift 18/18，Rust 4/4，BUILD_PASSED。下载复核 ZIP 摘要及未签名 iPhone arm64 IPA，build 13，1015973 字节，SHA-256 c2ac3b530940d2ca5ef76be0c245e5c2403cc77df6f53f6f49e39c94b126d1f2。

### D12 · 用户复开实测

DEVICE_VERIFIED：iOS 27.0.1 上使用已导入 RPPairing，重新打开后无需再次导入，RP 握手、配对验证、TLS-PSK/CDTunnel、RSD、受信任设备服务、系统版本有效只读响应均通过。仅本次只读调用，不代表持续在线。此前环境为 Surge，成功反馈未重述当次代理，暂不将两种环境分别标为已通过。LocalDevVPN 独立对照、另一代理独立对照、本机自配对、重签续期和真机切网恢复均无本次证据。

### D13 · 启动状态与回环端口

Linux Swift 18/18，Rust release 4/4。界面状态提取测试确认已保存/已加载和认证/在线状态分离，单次发现仅限自动端口且尚未完成握手，手动端口不覆盖。Swift → Rust 本地虚构服务：同进程握手成功、断开失败、再次成功；取消、EOF、错误数据与超时均正确停止。两档调用栈各 12/12 正常处理 EOF。D12 的钥匙串、RP 库和 TransportKit 均比对一致。D13 真实网络切换、Bonjour 实机发现和本机配对未验证。

[真机目标构建 27c80f3](https://github.com/Rhodesen/arc-ios/actions/runs/49272803782) Swift 18/18、Rust 4/4、未签名 arm64 IPA（build 14）复检通过。ZIP 摘要及包中权限、文件类型、许可通知已核对。IPA SHA-256 66a240ec95f3d7188108c164f0b661727ccb63eceffb20f8ba41e797aaf3efe9。

[独立启动检查](https://github.com/Rhodesen/arc-ios/actions/runs/49286387694) SIMULATOR_VERIFIED 3/3。模拟器隔离副本使用虚构文件直接走 importDocument、钥匙串和原启动界面，三个进程分别验证首次保存、强制结束后重开、原包覆盖安装后重开。后两次无文件名，标签显示已有记录、已保存、已加载、未认证、未连接。未执行第三方重签或真实设备认证。
[选择器第一次](https://github.com/Rhodesen/arc-ios/actions/runs/49275590420) 首次断言超时但后续画面已回读成功，随后两次通过，第四次未找到导入按钮。[再测](https://github.com/Rhodesen/arc-ios/actions/runs/49281578392) XCTest 合成点击超时。整组未通过，和独立恢复测试分开记录。

### D13 · DEVICE_VERIFIED / USER_ACCEPTED

用户正式验收 iOS 27.0.1：Surge、LocalDevVPN 两条路径的回环和认证、两者切换、重启后恢复显示、免重复导入认证及只读查询、本机自配对、导入无闪退。依据为用户真机报告，未推断两种导入入口各自覆盖率、其他代理、跨团队重签或免费签名。此前 XCTest 超时记录仍有效。

### P04-A

[Actions 49333204981](https://github.com/Rhodesen/arc-ios/actions/runs/49333204981) · 8f7819c · macos-15-intel、Xcode 16.4、iOS SDK 18.5。独立 UIKit 实验 BUILD_PASSED，未签名 iPhone arm64 与模拟器构建成功。真机目标未携带描述文件、.so 或 .pb。

模拟器首次启动和终止进程后重启均通过预设断言。每次使用新目录，空目录和分别缺一个库时真实构造函数抛出 librariesNotFound。两个同名空文件仅通过存在性检查，未加载执行。未发起认证、未验证跨启动持久化。真实本地生成 BLOCKED，免费签名与 iOS 27.0.1 真机 UNVERIFIED。见[依赖与解锁条件](Research/LOCAL_ANISETTE.md)。

### P04-A2

[Actions 49341219705](https://github.com/Rhodesen/arc-ios/actions/runs/49341219705) · 506ee33 · Xcode 16.4 / SDK 18.5。未签名 iPhone arm64 与模拟器构建通过。模拟器首次下载官方包、两库摘要校验、客户端构造、终止后禁用下载复用、同长度损坏副本拒绝均通过。未执行库、未测 Apple 初始化、生成、登录或团队查询。APK v2 签名由独立 Linux 检查验证，应用使用固定摘要。无 IPA 发布。

P04-A 扩展选型仅源码与公开资料复核，见 [证据](Research/AUTH_OPTIONS.md)。未构建、未登录、未执行真机操作，不新增兼容性通过项。

### D01 / P04-A3 · 9ebcc29

[Actions 49350211513](https://github.com/Rhodesen/arc-ios/actions/runs/49350211513) Xcode 16.4，未签名 arm64 与模拟器构建通过。Linux 与 macOS 各 24 项合成分类断言通过。模拟器调用控件动作验证单项、批量、菜单配置存在及详情导航，非物理触控或长按。截图确认三个原生应用独立 Refresh、Refresh all、无三点。下载 ZIP 与 GitHub SHA-256 一致。复检 Info.plist、MIT 许可及目录，无描述文件、运行库、认证引擎。此次未触发下载按钮，免费签名安装、iOS 27.0.1、长按手势及设备校验待验。没有真实认证或 HTTP 401、-80046 实测。

### Concept 03 · 模拟器整改

[首次运行](https://github.com/Rhodesen/arc-ios/actions/runs/49363459545) 编译与断言通过，人工复查发现底栏标签挤压、深色状态栏对比不足及样例截图跳转过早。该版拒收。修正底栏优先级、状态栏样式，增加每个标签至少 72 pt 的断言，并分开截图与导航测试。

[复测 73d0b0e](https://github.com/Rhodesen/arc-ios/actions/runs/49366221920) 通过设备适配层类型检查与模拟器构建。默认页无虚构数据，未配对时不报验证通过，Refresh all 禁用。隔离测试检查两行禁用续签、按钮宽度、菜单配置及触发详情。已校验下载 ZIP 摘要并目视核对 1206×2622 浅色、深色及 Debug 样例三张截图。未实际长按，未验证大字体、设备端链接、跨应用钥匙串共享或真机复测。仅模拟器审图，无 IPA。独立预览标识与 D13 不同，不推断能读到旧应用钥匙串。

D13 目录及原有资源实验无差异。既有 24 项合成分类断言通过，不构成实际认证证据。未调用 Apple 认证、第三方认证或重复验证 APK。

## P04-Z1 / E1 · 2026-12-14

- [Zeus 版本及 SideSign 调用对照](Research/ZEUS.md) 已核对 21 条发布记录与最新包公开说明，未连接认证服务。D13 核心相对 d13-device-verified、预览与本地实验相对 96972f2 均无差异。
- Linux 离线认证安全测试 11/11 通过，覆盖提供方缺失与失败、禁止跳转及代理、错误脱敏、令牌与传输错误区分等。本机不受信 TLS 证书在 HTTP 前被拒绝。
- [首次交叉编译](https://github.com/Rhodesen/arc-ios/actions/runs/49378755284) 离线缺少宿主构建依赖 core_detect，改为按锁文件获取宿主与目标依赖。
- [复测](https://github.com/Rhodesen/arc-ios/actions/runs/49398119211) BUILD_PASSED，仅 iPhone arm64 Rust 认证子集 rlib。未链接 App，无 IPA。Apple 授权、免费团队和证书流程 UNVERIFIED。

## P04-B/C/D · Mac V3 测试包

- Linux 锁定依赖离线测试 18/18，含未同意拒绝、取消释放、跨提供方恢复拒绝、请求字段及目标白名单、注册消息、401/503/-80046 脱敏、未知会员分类。本机不受信 TLS 证书在 HTTP 前被拒绝。检查构造的请求和合成消息，不代表真实登录全程抓包。
- 公开 V3 client_info 单次无账户 GET 返回 200，平台字段声明 Mac。尚未验证运营者的实际运行环境、留存及服务容量。无真实凭据进入测试、CI 或仓库。D13 核心与验收标签无差异。
- 真机待验收。首次同意后由本人登录并按需输入验证码，检查免费团队与首个团队三项只读权限，强制退出重开确认会话恢复。仅报告阶段与错误码，不发送账户、团队名、验证码或截图。真实授权均 UNVERIFIED。
- [Actions 构建](https://github.com/Rhodesen/arc-ios/actions/runs/49400419329) dd6733b，Xcode 16.4，iPhone arm64 BUILD_PASSED。[未签名 IPA](https://github.com/Rhodesen/arc-ios/actions/runs/49400419329/artifacts/16814275501) 2,528,110 字节，下载后复核 SHA-256 94fc71b84d55a5e5e30be160156d032a95feb2efbab62bbbc36ff244a34ba955 与 CI 相同。ZIP 校验通过，包内仅 Mach-O、Info.plist、Notices.txt。无签名载入命令、描述文件或额外授权。新增第 18 项仅测试取消和未同意分支，未改变包内逻辑。

## P04 验收 / P05 预验收

- 用户在 iPhone 报告 Apple ID 登录、授权、免费团队查询、证书与 App IDs 及描述文件读取、Keychain 持久化、重启恢复、免密码重验均通过。P04-B/C/D 对应范围 DEVICE_VERIFIED / USER_ACCEPTED。独立验证码分支、付费团队与过期处理未报告。
- Linux P04 隔离 18/18，P05 Rust 资源操作门禁 1/1。D13 常规用例首次跳过服务测试，Tests/local.py 启用本地服务后 18/18 通过。未改已验收核心。
- 本地 OpenSSL 临时密钥、合成证书及 CMS 夹具。CSR 自检、失效证书、错配私钥、不受信描述文件拒绝通过。合成资源测试覆盖额度缺失、不足、重复 ID、计划变动不写入、申请结果未知不重发、注册成功但应答中断后同步复用。无 Apple 账户资源写入。
- Linux Swift 6.1.2、LLVM lld 19，编译自有 C 源至 arm64 iOS Mach-O。主应用、扩展、Framework、dylib 连签两次，分别校验 CMS、代码页，核对主应用签名特殊槽及扩展描述文件。验证禁用扩展、篡改检测、输出 CRC/文件哈希与输入不变。七类异常归档均被拒绝。测试端合成证书不能证明 Apple 签名链、安装或运行通过。
- Actions 49405225106 排队未分配机器，取消后改用 P04 同款 macOS runner。[首次编译](https://github.com/Rhodesen/arc-ios/actions/runs/49406073481) 在 libc++ 路径迭代绑定临时值失败，改只读引用，Clang 复测后 [03113fb 复建](https://github.com/Rhodesen/arc-ios/actions/runs/49407025798) Xcode 16.4 BUILD_PASSED。
- [未签名 IPA](https://github.com/Rhodesen/arc-ios/actions/runs/49407025798/artifacts/16814804521) 下载后确认 3,900,976 字节，SHA-256 bc9eeb23cffd5d9a5dd22b7fd1c6db7cc63ab13edd6287db5fa43efb56765286 与 CI 一致。外层和 Probe 都为 arm64 iOS，无签名载入命令、私钥或真实描述文件。提取实际内置 Probe（8,981 字节 IPA），在 Linux 用相同签名桥接与临时证书再签两次，CMS、代码页、特殊槽、篡改检测、封包及原包不变通过。未用 Apple 实际签名材料，不计为 iPhone 签名成功。

## P05 阻塞修复（UDID 识别与 IPA 导入）· 2026-12-15

- 真机前轮失败记录：用户点击“预检自有测试应用”提示“当前签名描述文件无法唯一确定本机”；点击“导入 IPA”后系统文件选择器点击 IPA 无响应。
- 本地 Linux 环境检查（Debian 13 x86_64，无本地 Swift/Rust/Clang/Xcode）：
  - `bash -n` 静态检查 `build.sh`、`offline.sh`、`native.sh` 通过；`python3 -m py_compile` 检查 `generate.py`、`assemble.py`、`adapt.py`、`fixtures.py` 通过。
  - `generate.py` 针对固定 `isideload aa13fece` 干跑通过，确认合并后的 `Cargo.toml`、`rp/Cargo.toml`、`Cargo.lock`（295 个锁定包，保留 P04/D13 版本）为合法 TOML，且 `Lab.swift`、`Combined.h`、`src/lib.rs` 导出 `arca_rp_probe` 与 `arca_rp_udid`。
  - `assemble.py` 干跑通过，确认主包 `Info.plist` 保留 `org.example.arca.authlab`、版本号 `3`、`NSBonjourServices`、Scene 入口、`com.apple.itunes.ipa` 与配对文档类型声明、`LSSupportsOpeningDocumentsInPlace=true`、未启用 `UIFileSharingEnabled`，且内置 `Probe.fixture` 不携带宿主声明。
  - 冻结目录核验：`Research/AuthEngine`、`Research/TransportPrototype`、`Modules/TransportKit` 相对 `HEAD` 零差异。
- GitHub Actions `macos-15-intel` 实测（提交 `f6ae18d`，[Actions 49644955656](https://github.com/Rhodesen/arc-ios/actions/runs/49644955656)，Xcode 16.4 / Build 16F6 / iOS SDK 18.5）：
  - **P05 主机 Swift + zsign + OpenSSL 单元测试（`OfflineTests.swift`）**：全通（UDID 格式/单多无设备列表描述文件/错配与不可用安全停止/D13 端点与单次重试、IPA 分类/复制模式临时清理/外部原件保留/异常文件与 iCloud 拦截/选择器状态机、额度与映射恢复、7 项恶意 ZIP、arm64 连签两次 + CMS/页/特殊槽哈希 + 篡改检测 + 往返一致与原包不变）。
  - **D13 TransportKit XCTest 回归（`Tests/local.py`）**：18/18 通过（`LabTests` 12/12、`RecordTests` 6/6，0 失败）。
  - **P04 认证 + P05 portal Rust 回归（`cargo test --lib`）**：19/19 通过（含本机不受信任 TLS 证书在 HTTP 前被拒绝，以及 `consent_and_no_revocation`）。
  - **D13 RP + P05 UDID Rust 单元测试（`cargo test -p arca_rp --lib`）**：7/7 通过（D13 既有 4/4 + UDID 格式校验、Lockdown/RSD 交叉核验、512 KiB 小栈 EOF FFI 安全返回 3/3）。
  - **iPhone `arm64` 构建与产物独立复核**：`ArcaAuth` 与 `Probe` 均验证为 `arm64`、`platform IOS`、无签名。下载 [未签名 IPA](https://github.com/Rhodesen/arc-ios/actions/runs/49644955656/artifacts/16930192662)（ZIP 4,369,725 字节，解压 `Arca-P05.ipa` 4,386,911 字节），本地计算 SHA-256 `ebcbca7553756c00950002e64148d652d1337cad7c723f17584d606e3c9fbd38` 与 CI 完全一致。核验包内仅含 `ArcaAuth`、`Info.plist`、`Notices.txt`（含 `isideload`、`idevice`、`zsign`、`MiniZip`、`OpenSSL` 许可）及 `Probe.fixture`（8,981 字节，干净无宿主声明）；核验 `CFBundleIdentifier=org.example.arca.authlab`、`CFBundleVersion=3`、`NSBonjourServices`、Scene 入口、IPA/配对文档类型、`LSSupportsOpeningDocumentsInPlace=true`、未开 `UIFileSharingEnabled` 且二进制零敏感路径/标记。
  - *(注：此前试跑 `49613988020` 修复测试断言抛出闭包，`49615682597` 修复宿主测试继承 iOS 部署目标，`49616914623` 补齐 `ARCA_TEST_PORT` 临时不受信任 TLS 服务端，随后 `49644955656` 全绿通过。)*
- 仍未验证项（UNVERIFIED）：真机 iOS 真实系统文件选择器点选 IPA、“文件 → 打开方式”冷/热启动导入 IPA、真机 Surge/LocalDevVPN 经 D13 获取真实本机 UDID、真实 Apple 开发证书/App ID/描述文件预检与签名、安装及运行。上述主机与单元测试及临时证书签名结果均不代替真机或真实 Apple 签名验收。

## P05 深度优化、兼容性重构与轻量化 · 2026-12-15

- 本地 Linux 环境静态检查（Debian 13 x86_64，无本地 Swift/Rust/Clang/Xcode）：
  - `bash -n` 校验 `build.sh`、`offline.sh`、`native.sh` 通过（`SOURCE_VERIFIED`）。
  - `python3 -m py_compile` 校验 `generate.py`、`assemble.py`、`adapt.py`、`fixtures.py` 通过（`SOURCE_VERIFIED`）。
  - `generate.py` 对 `AuthEngine/Lab.swift` + `Panel.swift` 全部 5 处锚点匹配唯一性通过（1/1）；`P5.h` 与 `portal.rs`/`Key.cpp`/`Archive.cpp` 全部 C ABI 符号对齐；签名核心 4 文件零 `import UIKit` 依赖。
  - 冻结目录核验：`Research/AuthEngine`、`Research/TransportPrototype`、`Modules/TransportKit` 相对 `HEAD` 零差异。
- GitHub Actions `macos-15-intel` 实测（提交 `d136f05`，[Actions 49670765403](https://github.com/Rhodesen/arc-ios/actions/runs/49670765403)，Xcode 16.4 / Build 16F6 / iOS SDK 18.5，日志凭据扫描 0 泄露）：
  - **P05 主机 Swift + zsign + OpenSSL 单元测试（`OfflineTests.swift`）**：7/7 测试组全通（`UNIT_TEST_PASSED`）：
    1. 本机 UDID 格式校验、单/多/无设备列表描述文件、错配拦截、持久化 UDID 绑定配对指纹缓存及失效、`ExtensionDescriptor` 扩展点分类、`DiskSpaceGuard`。
    2. IPA 分类、复制模式临时清理、外部原件保留、异常文件/iCloud 拦截与选择器生命周期。
    3. `TeamTier`（free/paid/unknown）、4 态 App ID 额度模型（含缺失 `availableQuantity` 不等于 0、显式 0 阻断）与结构化 `PortalError`（401 / -80046 / 503 / 37 / 35 / 超时只读与写入区分 / 取消）。
    4. 语义级权限引擎：多组 App Groups 独立映射不合并、`beta-reports-active` 自动清理、通配符与多钥匙串组重映射、SideStore `#1616` 5 阶段追踪（未获描述文件授权严禁签入 Mach-O）、可选付费能力降级确认、免费核 VPN/私有/未知权限保守拦截。
    5. 7 项恶意 ZIP 防护与非 Apple 根证书描述文件拒绝。
    6. `LocalCertificateProvider` 纯离线本地签名（0 Apple ID / VPN / Anisette / 网络）、`AppleAccountProvider` 局部写入账本恢复与无二次预检、`SubmissionGuard` 防重、`CachedMaterialProvider` 热缓存 0 网络请求、单次解包可逆扩展切换与原地移除。
    7. `arm64` 连签两次 + CMS 证书钉扎 + 原生零拷贝页哈希 + 特殊槽 + 1 bit 篡改拦截 + 流式封包验证 + 输入 IPA 不变。
  - **离线可复现微基准（5 轮中位数，`macos-15-intel` 实测）**：
    - Fixture IPA：解包 `23.69 ms`（19.36–208.67）、签名 `91.85 ms`（39.91–408.16）、校验 `3.33 ms`（2.99–4.55）、流式封包+SHA-256/CRC32 校验 L1 `11.77 ms`（6.69–53.65，无 `checked/` 二次落盘解压）。
    - 8 MiB（2,048 页）CodeDirectory 哈希：原生 C++ 零拷贝 `p5_verify_pages` 中位数 `50.06 ms`（45.43–61.58）vs 旧 Swift `Data.subdata` 循环 `64.37 ms`（55.70–72.28）（中位数降低 22.2%，零每页 Swift `Data` 堆分配；前次试跑 `49668234976` 实测 `32.70 ms` vs `50.64 ms`，降幅 35.4%）。
  - **D13 TransportKit XCTest 回归（`Tests/local.py`）**：18/18 通过（`LabTests` 12/12、`RecordTests` 6/6，0 失败，`UNIT_TEST_PASSED`）。
  - **P04 认证 + P05 `PortalRuntime` Rust 回归（`cargo test --lib`）**：21/21 通过（P04 18/18 含本机不受信任 TLS 握手在 HTTP 前拒绝 + P05 3/3：`consent_and_no_revocation`、`session_key_isolates_accounts_and_origins`、`error_code_does_not_leak_http_200`，`UNIT_TEST_PASSED`）。
  - **D13 RP + P05 UDID Rust 单元测试（`cargo test -p arca_rp --lib`）**：7/7 通过（`UNIT_TEST_PASSED`）。
  - **iPhone `arm64` 构建与产物独立复核（`BUILD_PASSED`）**：`ArcaAuth`（11,338,752 字节）与 `Probe` 均为 `arm64`、`platform IOS`、无签名。下载 [未签名 IPA 产物 16943085629](https://github.com/Rhodesen/arc-ios/actions/runs/49670765403/artifacts/16943085629)（ZIP 4,497,729 字节，解压 `Arca-P05.ipa` 4,514,694 字节，较上版 4,386,911 字节增长 127,783 字节 / +2.9%，零新增第三方依赖），本地独立计算 SHA-256 `cffa18146d3fc2c1bd68e9b977f315e47fe43be8e4db6bb3e2890b1a12fe514f` 与 CI 完全一致。核验条目严格为 `ArcaAuth`、`Info.plist`（`CFBundleIdentifier=org.example.arca.authlab`、`CFBundleVersion=4`、Scene/IPA/配对/Bonjour 声明完整且未开启 `UIFileSharingEnabled`）、`Notices.txt`（含 `isideload`、`idevice`、`zsign`、`MiniZip`、`OpenSSL`）与 `Probe.fixture`（8,981 字节，干净无宿主声明），二进制零 `/Users/`、`/root/`、私钥或 Token 标记。
  - *(注：此前试跑 `49664259287` 对齐上游 `AnisetteDataResponse::Data(AnisetteData)` 变体名，`49665323487` 为 `Identity` 补充可选 `p12Data` 以支持测试合成非 WWDR CA 链，`49668234976` 改为显式 `==`/`!=` 保持 `SessionKey` 不可 `Debug` 格式化，随后 `49670765403` 全绿通过。)*
- 仍未验证项（`UNVERIFIED`）：真机冷启动可交互实测耗时、真机真实系统文件选择器与外部导入、真机 Surge/LocalDevVPN 经 D13 获取并持久化 UDID、真实 Apple 账户首签/热签网络请求实测、真实 App Groups 远端创建与关联、实际下载描述文件对 `increased-memory-limit` 的授权结果；安装与运行时生效验证属 P06。

## P05 `enroll` 错误码 5405 专项修复 · 2026-12-15

- 真机前轮失败记录：签名 Arca 自身 IPA 预检确认后，在 `enroll`（`QH65B2/ios/addDevice.action`）阶段收到 Apple `resultCode = 5405`，程序停止后续写入。
- 源码与上游对照验证（`SOURCE_VERIFIED`）：核对 `isideload aa13fece`、`SideSign 752d1ef6`、`nab138/iloader#715` 与 `altstoreio/AltStore#160`，确认 `5405` 为 Apple 开发团队已达最大可注册 iPhone/iPad 设备数量上限。
- GitHub Actions `macos-15-intel` 实测（提交 `ff30258`，[Actions 49701347889](https://github.com/Rhodesen/arc-ios/actions/runs/49701347889)，Xcode 16.4 / Build 16F6 / iOS SDK 18.5，日志凭据扫描 0 泄露）：
  - **P05 主机 Swift + zsign + OpenSSL（`OfflineTests.swift`）**：7/7 测试组全通（`UNIT_TEST_PASSED`），新增验证 `PortalError` 5405/35 结构化诊断、`enroll` 5405 先于证书申请拦截（确认 `issue`/`register`/`addGroup`/`profile` 零调用）、`enroll` 35 只读 `listDevices` 复核（零写重试）、`listDevices` 去空格/大小写/连字符归一化匹配及预检页团队设备数量汇总。离线微基准 5 轮中位数：8 MiB 代码页零拷贝 C++ `21.17 ms` vs 旧 Swift 循环 `32.81 ms`（-35.5%），校验 `1.94 ms`，流式封包 L1 `5.26 ms`。
  - **P04 认证 + P05 `PortalRuntime` Rust**：22/22 通过（含新增 `record_dev_error_captures_sanitized_5405_structure` 校验 `5405`/`httpCode`/`resultString`/`validationMessages` 采集及邮箱/UDID 脱敏，`UNIT_TEST_PASSED`）。
  - **D13 RP + P05 UDID Rust**：7/7 通过（`UNIT_TEST_PASSED`）；**D13 TransportKit XCTest**：18/18 通过（`UNIT_TEST_PASSED`）。
  - **iPhone `arm64` 构建与产物独立复核（`BUILD_PASSED`）**：下载 [未签名 IPA 产物 16954814480](https://github.com/Rhodesen/arc-ios/actions/runs/49701347889/artifacts/16954814480)（ZIP 4,510,136 字节，解压 `Arca-P05.ipa` 4,527,347 字节），本地 SHA-256 `ef1a3ef016b267078d11719cf96b2e02984990aac31ad6541c5f20a75d196ae3` 与 CI 完全一致，`CFBundleIdentifier=org.example.arca.authlab`、`CFBundleVersion=5`，条目白名单与二进制 0 隐私/凭据标记校验通过。
- 仍未验证项（`UNVERIFIED`）：真机覆盖安装构建号 5 后的只读预检（核实当前 Apple 账户实际已注册设备数、证书状态及脱敏后 Apple 原始返回文本）与真实 Apple 签名。

## P05 Apple ID 登录「Mac 辅助服务 · 未通过」专项排查与修复 · 2026-12-15

- **`https://ani.sidestore.io` 实测结果（2026-12-16 UTC 03:09–03:11）**：
  - DNS 解析 `212.56.43.84`（10.6 ms）；TLSv1.3（`TLS_AES_128_GCM_SHA256`），Let's Encrypt `YE1`，SAN `ani.sidestore.io`，有效期 `2026-12-09` 至 `2027-03-09`。
  - `GET /v3/client_info` 连续 6 次均返回 HTTP 200（682–4971 ms，Caddy 负载均衡 `ani:6969`/`6970`/`6971`/`6972`，`anisette-v3-server (native-c 0.2.0)`），返回字段含有效 `Mac` 平台声明与可打印 ASCII `user_agent`。
  - `wss://ani.sidestore.io/v3/provisioning_session` 返回 `HTTP 101 Switching Protocols` 并下发首帧 `{"result":"GiveIdentifier"}`。
  - `POST /v3/get_headers` 对未注册/失效 `adi_pb` 返回 HTTP 200 `{"message":"not provisioned for this server (-45061); reprovision required: ...","result":"GetHeadersError"}`。
- **P04/P05 差异与 Keychain 只读核验（`SOURCE_VERIFIED`）**：`Research/AuthEngine` 相对 `p04-device-verified` 认证代码 0 差异；`org.example.arca.authlab` 与 Keychain 服务/账号/4 键结构完全一致；定位到 `v3.py` `force=true` 硬拒绝 `-45061` + `Lab.swift` 新登录透传旧 `saved.record` 双重根因。
- **GitHub Actions `macos-15-intel` 实测（提交 `33ef051`，[Actions 49770890353](https://github.com/Rhodesen/arc-ios/actions/runs/49770890353)，Xcode 16.4 / Build 16F6 / iOS SDK 18.5，日志凭据扫描 0 泄露）**：
  - **P05 主机 Swift + zsign + OpenSSL（`OfflineTests.swift`）**：8/8 测试组全通（`UNIT_TEST_PASSED`），新增覆盖全部 12 项认证回归场景（P04 回归、覆盖安装与冷热启动会话恢复、Anisette `-45061`/503/超时/畸形数据隔离不清除钥匙串、钥匙串缺失与损坏、401/`-80046` 会话过期区分、多次启动零重复联网初始化、网络/代理切换与 P05 预检回归）。5 轮离线微基准：8 MiB 代码页零拷贝 C++ `18.91 ms` vs 旧 Swift 循环 `26.38 ms`（-28.3%），校验 `1.66 ms`，流式封包 L1 `5.09 ms`。
  - **P04 认证 + P05 Portal/Anisette Rust**：24/24 通过（P04 冻结 18/18 含本机不受信任 TLS 拒绝 + P05 6/6 含 `auth_diag_tracks_substage_http_45061_and_reprovision` 与 `probe_anisette_rejects_invalid_origin_offline`，`UNIT_TEST_PASSED`）。
  - **D13 RP + P05 UDID Rust**：7/7 通过（`UNIT_TEST_PASSED`）；**D13 TransportKit XCTest**：18/18 通过（`UNIT_TEST_PASSED`）。
  - **iPhone `arm64` 构建与产物独立复核（`BUILD_PASSED`）**：下载 [未签名 IPA 产物 16986597124](https://github.com/Rhodesen/arc-ios/actions/runs/49770890353/artifacts/16986597124)（ZIP 4,546,425 字节，解压 `Arca-P05.ipa` 4,564,182 字节），本地 SHA-256 `0dc6d9976d059f25c173a8cb1e4ce8faf6da7cd995f989f5504c6eff75bdc2cd` 与 CI 完全一致；`CFBundleIdentifier=org.example.arca.authlab`、`CFBundleVersion=6`，条目白名单、许可清单与二进制 0 隐私/凭据标记校验通过。
- 仍未验证项（`UNVERIFIED`）：真机覆盖安装构建号 6 后的独立辅助服务只读检测、免密码重验（含 `-45061` 自动重注册恢复）、切换新 Apple ID 登录与真实 Apple 预检/签名。

## P05 Apple ID 登录 Stage 2「Apple 账户 · 未通过」专项诊断与修复 · 2026-12-16

- **真机 Build 6 复测记录**：独立只读检测 `https://ani.sidestore.io` 通过（`1291 ms`），登录已通过 Stage 1，在多个不同 Apple ID 上均于 Stage 2 返回 `"Apple 账户 · 未通过"`（无错误码），且界面 `Mac 辅助服务` 仍显示 `未检测`。
- **源码与上游对照实证（`SOURCE_VERIFIED`）**：
  - `Research/AuthEngine`、`Research/TransportPrototype`、`Modules/TransportKit` 相对 `p04-device-verified` 认证/通信代码 0 差异。
  - 实时请求 `https://ani.sidestore.io/v3/client_info` 确认为 `{"client_info":"<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>","user_agent":"akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"}`；核对固定 `isideload aa13fece`（commit `a0742ec2` / Issue `#35` / PR `#26`）与 `SideSign 752d1ef6` 确认：`v3.py` 丢失现代 macOS `client_info` 升级、未实现 `MacProvider::resync`（`hsc == 434`）、上游 `req2` 复用旧 `cpd`、`bridge.rs::status` 将非 `401/503/-80046/429` 错误全部抹零为 `0`，且 `AuthState.swift` 未同步已通过的 Stage 1 状态。
- **GitHub Actions `macos-15-intel` 实测（提交 `f753594`，[Actions 49787042777](https://github.com/Rhodesen/arc-ios/actions/runs/49787042777)，Xcode 16.4 / Build 16F6 / iOS SDK 18.5，日志凭据扫描 0 泄露）**：
  - **P05 主机 Swift + zsign + OpenSSL（`OfflineTests.swift`）**：8/8 测试组全通（`UNIT_TEST_PASSED`），新增覆盖 Stage 2 结构化 Apple 错误诊断（`-22406`、`2fa_sms_send` HTTP 403、`repair_required`、`grandslam_lookup` 传输异常、`434` resync 隔离、Stage 1 状态同步与钥匙串保留）。
  - **P04 认证 + P05 Portal/Anisette Rust**：27/27 通过（P04 冻结 18/18 含本机不受信任 TLS 拒绝 + P05 9/9，含 `auth_diag_tracks_stage2_apple_ec_hsc_http_and_resync`、`normalize_client_info_upgrades_outdated_macos_10_only`、`provider_audit_allows_resync_schema_and_blocks_secrets`，`UNIT_TEST_PASSED`）。
  - **D13 RP + P05 UDID Rust**：7/7 通过（`UNIT_TEST_PASSED`）；**D13 TransportKit XCTest**：18/18 通过（`LabTests` 12/12、`RecordTests` 6/6，`UNIT_TEST_PASSED`）。
  - **iPhone `arm64` 构建与产物独立复核（`BUILD_PASSED`）**：下载 [未签名 IPA 产物 16994337692](https://github.com/Rhodesen/arc-ios/actions/runs/49787042777/artifacts/16994337692)（ZIP 4,557,040 字节，解压 `Arca-P05.ipa` 4,573,175 字节，`ArcaAuth` 二进制 11,488,064 字节），本地独立计算 SHA-256 `697fc77a0cb4b72bf976d6a1e99f42b9fcee722c9f0109a18c0b10ca0f31e827` 与 CI 完全一致；`CFBundleIdentifier=org.example.arca.authlab`、`CFBundleVersion=7`、`UIFileSharingEnabled` 未开启，条目白名单与二进制 0 隐私/凭据标记校验通过。
  - *(注：前次试跑 [49785108276](https://github.com/Rhodesen/arc-ios/actions/runs/49785108276) 在 `grandslam.rs` 发现 `get_signed_integer("hsc")` 返回 `Result<i64>` 而非 `Option<i64>`，提交 `f753594` 修正为 `if let Ok(_hsc)` 后 `49787042777` 全绿通过。)*
- **仍未验证项（`UNVERIFIED`）**：真机覆盖安装 Build 7 后原有 P04 会话恢复/免密码重验、真机新 Apple ID 登录（含 2FA 弹窗与团队查询）、重启应用会话恢复及登录失败诊断实测。
