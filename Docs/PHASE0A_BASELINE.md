# Phase 0A+ · 1317a40 回归基线、测试覆盖矩阵、迁移策略与修订版 Phase 0B 方案

> **范围锁定**：仅含测试代码、CI 测试门禁与文档基线。未修改任何生产签名逻辑、P06 设备写入实现、正式 UI、证书资源或 D13/P04 冻结核心。
> **证据边界声明**：**参考模型测试 PASS 仅验证设计契约，绝不等同于当前 `1317a40` 生产逻辑已安全**；所有测试严格区分四类证据级别。

## 1. 测试覆盖矩阵（严格区分四类证据级别）

| 类别 | 用例 / 套件 | 覆盖内容与反例 | 执行环境 | 证明边界 |
| :--- | :--- | :--- | :--- | :--- |
| **一、生产源码基线检查 (`1317a40`)** | `test_a1`~`test_a4`, `test_b1`~`test_b2` | 冻结核心锚点；R-04 修正后正常清理链路与冷启动遗漏基线；`Archive.cpp` 5 项解包硬上限锁死；`p06_install.rs` `misagent connect` 与 `mis.install` 共用 `rc=17` 实证；`adapt.py:18` 与 `EntitlementsAndPlan.swift:726,1118` 通配符阻塞最小复现 | Python (Linux & macOS) | 仅锁死 `1317a40` 源码现状与已证实缺陷 |
| **二、参考契约模型测试（Python + Swift 1:1 同步）** | `test_c01`~`test_c11`, `test_e1`~`test_e2`, `test_f`, `test_g` 及 `Phase0ASwiftTests.swift` | 全部 15 类对抗反例：① 跨应用同 Team/Prefix/Cert (`com.a` vs `com.b`) 清理与兼容性阻断；② 不同 Team 同 Bundle ID；③ 不同 App ID Prefix；④ 新 Profile 过期/未生效/缺 UDID；⑤ 新 Profile 缺 App Groups/Keychain 权限；⑥ 主应用与扩展错配；⑦ 多应用共享描述文件；⑧ 通配符旧 Profile 保留 & 新通配符不删精确旧 Profile；⑨ 新 UUID 写前已存在致回读无法证明本次写入；⑩ 同版本同 Team 外部换证覆盖（禁止标 `liveVerified`）；⑪ 第 N 份超时而前 N-1 份成功；⑫ `rc=17` 分别在连接前/首写/部分成功后；⑬ 安装成功但删旧失败/回读失败；⑭ 实时读取失败+陈旧缓存 Fail-Closed；⑮ Legacy v1 无叶证书安全迁移 | Python + OpenSSL 合成 CMS (Linux/macOS)；Swift 5 (macOS 强制执行，缺失即失败) | 仅验证 Phase 0B/0C/0D 目标设计契约无反例缺口，**不代表生产代码已修复** |
| **三、真实生产代码离线测试** | `Tests/local.py` (18/18 XCTest) + `Tests/Phase0A/run_macos_rust_tests.sh` | ① D13 `TransportKit` 18/18 生产 XCTest；② 冻结核心引擎（`generate.py`）：D13 RP + P05 UDID + P04/P05 Auth/Portal（含不受信任 localhost TLS 拒绝）；③ 实际集成 P06 引擎（`generate.py` + `ArcaApp/Engine/patch_engine.py`）：`cargo test -p arca_rp --lib`（编译 `p06_install.rs` + P06 `idevice` features）+ `cargo check --lib`（编译全部 `arca_p6_*` FFI） | macOS CI 强制执行 | 验证真实生产 Rust/Swift 离线路径；另记录实查限制：`patch_engine.py:98-107` 给 `Input` 增 `skip_checks` 未同步更新 `bridge.rs:327` 测试字面量，导致补丁后根 crate `cargo test --lib` 暂无法编译，留待 Phase 0B 修复 |
| **四、真实设备实测** | `Docs/TEST_RESULTS.md` T01–T08 | iPhone 真机签名/安装/回读/启动分别验收 | Phase 0A+ 不执行 | **`UNVERIFIED`**（留待 Phase 0D） |

## 2. 三层正交契约边界（Phase 0A+ 修订）

1. **`IdentityTrustLevel`（仅描述已安装二进制的身份掌握程度）**：
   - `liveVerified`：仅当存在同会话直接签装/密码学直接证据时成立。
   - `recordedConsistent`：历史 Arca 收据 + 单份精确单证书 Profile + Portal 证书有效。**诚实定性为“高观测一致性”，严禁宣称为密码学级实时二进制验证。**
   - `recordedWeak`：多证书/多 Profile 或 Legacy v1 缺叶证书。
   - `unknown` / `conflicted`：无收据/读取失败或事实直接矛盾。
2. **`ProfileCompatibility`（独立评估候选新 Profile）**：独立校验目标 Bundle ID、Team、Prefix、`creationDate <= now < expirationDate`、目标 UDID/`ProvisionsAllDevices`、叶证书覆盖、必要 App Groups / Keychain Groups 与全部 `.appex` 对齐。
3. **`RenewalEligibility`（组合前两层给出保守策略）**：在不混淆可信度与自动操作资格的前提下，允许 `recordedConsistent + compatible` 维持单证书用户正常自动续签可用性；`recordedWeak + compatible` 仅允许增补写新 Profile（禁删旧、禁自动重签）；其余一律阻断自动写入。
4. **阶段感知逐项批次结果（`BatchWriteResult`）**：按 `WriteStage`（`connecting / installing / readback / cleaning`）+ 逐 App/逐 Profile 记录并同时汇总 5 态：`confirmedSucceeded`、`confirmedFailed`、`unknownOutcome`、`notAttempted`、`cleanupFailed`。**仅明确证明设备零写入（`stage == connecting && deviceUntouched == true`）才允许有限次重连重试**；`rc=17` 按发生阶段区分，不再简单等同于确定性拒绝。

## 3. 历史存档与用户迁移兼容策略

* 既有 `ManagedApps/<bundleID>/manifest.json`（`1317a40` v1 结构）保持只读兼容，新收据旁路写 `receipt.v2.json`，源码回滚至 `1317a40` 仍可读取旧清单。
* 缺少 `leafCertSHA256` 的历史存档迁移为 `recordedWeak`，不虚标 `liveVerified`；单证书用户在完成一次带回读的续签后可平滑写入 `receipt.v2.json`。

## 4. 修订版 Phase 0B 最小实施方案（待审核，暂未批准实施）

> **核心约束修订**：Phase 0B 尚未具备 Phase 0C 的签名收据与完整归属体系。**在缺乏明确归属证据时默认保留旧 Profile，严禁仅凭 Team ID 或 Bundle ID 猜测所有权。** 不为强凑“4 文件上限”牺牲可测试性，允许提取 1 个轻量纯策略 Swift 文件供宿主单测直接覆盖。

### 4.1 聚焦范围（6 项核心目标）
1. **写入结果结构化（逐 App/逐 Profile + 5 态汇总）**：在 `ArcaApp/Engine/p06_install.rs` 新增结构化返回（区分 `connecting` / `installing(idx)` / `readback` / `cleaning` 阶段与每项状态，分离 `misagent` 读取失败与空列表）。
2. **同隧道写后回读与写前 UUID 差集核实**：写前记录已有 UUID 集合，写入后在同一复用隧道回读 `misagent`；仅当新 UUID 写前不存在且写后出现才算确认本次写入成功；超时或回读失败一律归为 `unknownOutcome`。
3. **单应用失败隔离**：批量写入单点失败不再连坐已确认成功应用，未执行项标记 `notAttempted`，修复两处 `removeAll()` 抹除同批状态 Bug。
4. **未知结果禁止盲重试与静默重签**：仅 `stage == connecting && deviceUntouched == true` 允许最多 1 次刷新端点重连；`installing` 阶段失败/超时禁止原样重试与无确认自动 `runFullArchiveResign`。
5. **自续签末位保护**：移除 180 秒提前触发自续签强杀自身进程的逻辑，改为等待全部 `nonSelfIDs` 明确终结后再执行 `selfID`，并补齐单应用续签批次互斥。
6. **最小必要的安全清理与补丁测试修复**：在 Phase 0C 收据上线前，**仅当旧 Profile 属于本次同会话已证实归属且满足全部目标/权限/非通配/非共享/回读确认条件时才清理，否则默认保留**；同时修复 `ArcaApp/Engine/patch_engine.py:98-107` 未更新 `bridge.rs:327` `skip_checks` 字面量导致补丁后根 crate `cargo test --lib` 无法编译的问题。

### 4.2 底层加固证据与覆盖边界（不夸大消除全部崩溃）
* **8 MiB 线程栈 + `Box::pin`**：证据来自 D12/D13 已验收基线（`Research/TransportPrototype/RP/src/lib.rs:345`、`Research/SigningLab/device.rs:191` 为避免默认小栈下异步状态机溢出采用 8 MiB + `Box::pin`，而 `p06_install.rs:160,304,480,548,602` 缩水至 2 MiB 且无 `Box::pin`）。**覆盖范围**：仅缓解 `p06_install` 工作线程内 Tokio 异步状态机栈溢出风险，不覆盖堆 OOM、系统 Jetsam 或其他线程崩溃。
* **FFI `std::panic::catch_unwind`**：证据来自 `patch_engine.py:228-257, 370-535` 存在直接 `.lock().unwrap()` 跨 `extern "C"` 边界。**覆盖范围**：仅拦截 Rust unwind 型 panic 防止直接触发 C ABI UB/abort，**不覆盖** `panic = "abort"` 配置、空/悬垂外部指针导致的内存非法访问或底层 C/OpenSSL 崩溃。

### 4.3 回滚声明
* Phase 0B 采用独立 Git 提交。**`git revert` 仅代表源码级回滚，绝不代表真实设备 `misagent`/`installd` 或 Apple 开发者账户状态可无损回滚**；设备端已写入的描述文件须以实时回读状态为准。
