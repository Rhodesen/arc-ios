# P05 独立签名实验（深度优化版）

保持 P04 签名团队、Bundle ID（`org.example.arca.authlab`）与钥匙串访问组，覆盖安装且不卸载；P04 冷启动本地状态优先，不再于启动或前后台切换时无条件发起网络认证。

- **长生命周期会话运行时（`PortalRuntime`）**：复用 Tokio Runtime、`reqwest::Client` 连接池、`AnisetteClientInfo` 与 `GrandSlam`，25 秒 Anisette 头缓存按 `(origin, adsid, sha256(token), record_id)` 隔离，支持显式取消（`arca_portal_cancel`）、失效（`arca_portal_invalidate`）、只读 503 单次退避与结构化 `stage+code+readonly` 诊断；写操作零自动重试，严禁撤销路由。
- **本机身份与通用回环**：复用冻结 D13（RP + CDTunnel + RSD + Lockdown `UniqueDeviceID`）确认本机真实 UDID，并绑定 RPPairing SHA-256 指纹持久化至本机 Keychain（切后台不清空，仅在配对变更/冲突/损坏/主动重验时失效），明确区分已缓存 UDID 与 D13 在线态。
- **签名材料边界（`SigningMaterialProvider`）**：签名核心零 UIKit 依赖，分离 `AppleAccountProvider`、`CachedMaterialProvider`（有效本地材料齐全时零网络请求）与 `LocalCertificateProvider`（不依赖 Apple ID/VPN/Anisette 的纯离线签名）。
- **不可变 `SigningPlan`、4 态额度与语义权限引擎**：区分免费/付费/未知团队及 4 态 App ID 额度（缺失 `availableQuantity` 诚实展示为未知，不误判为 0；正确识别错误码 37），确认后直接执行最小必要写入（不再二次完整预检）与 `PartialWriteLedger` 局部恢复；按组件解析权限（保留多组 App Groups 独立映射不合并、自动清理 `beta-reports-active`、显式确认可选降级、保守拦截私有/未知与免费核能力、对 `increased-memory-limit` 实行 SideStore `#1616` 5 阶段追踪，严禁向 Mach-O 签入描述文件未授权权限）。
- **单次解包、原生校验与 `SignedAppBundle`**：IPA 单次解包 + 按 `NSExtensionPointIdentifier` 精准分类的可逆原地扩展移除（同步清理 `SC_Info/Manifest.plist`）；原生 C++ 零拷贝代码页哈希校验（`p5_verify_pages`）+ 流式封包 SHA-256/CRC32 校验（`p5_pack_verified`，消除二次落盘 `checked/`）；默认产出已验证 `SignedAppBundle`（供未来 P06 直接安装）并按需导出 IPA。
- **离线验证与构建**：见 `Research/SigningLab/offline.sh`、`Research/SigningLab/build.sh` 与 `.github/workflows/signing-lab.yml`。
