# Arca Transport Lab · P02 测试卡

本地源码快照。iOS 构建待验证，无 IPA。无需更换、卸载自签工具或现有代理。不要发送账户、地址、配置、设备标识或截图。

## 在 Mac 上安装

1. 解压完整源码 ZIP，保留 Modules 和 Research 的相对位置。安装并首次打开 Xcode，按提示安装 iOS 平台。双击 Research → TransportPrototype → TransportLab.xcodeproj。顶部选择 TransportLab。工程沿用 Xcode 的平台设置，不确定产品最低版本。
2. 可先选择模拟器，点击三角形 Run 检查界面。命令行可选运行 Research/TransportPrototype/verify-mac.sh 做无签名模拟器构建。模拟器不能证明手机路径可用。
3. 用数据线连接自己的 iPhone，在手机确认信任。在 Xcode 设置的 Accounts 或 Apple Accounts 中自行登录。点击左侧蓝色工程图标，选择 TARGETS 下的 TransportLab → Signing & Capabilities，开启自动签名，Team 选自己的 Personal Team。若标识冲突，仅在本地副本将 Bundle Identifier 改成不含姓名的随机唯一值。
4. 顶部设备选 iPhone，点 Run。若系统要求，在手机设置 → 隐私与安全性 → 开发者模式中按提示启用并重启。仅信任自己的开发者签名。若构建失败，停止，记录脱敏错误类别。不要提交签名设置或完整构建日志。

## 备选构建

在 Mac 的项目根目录执行 bash Research/TransportPrototype/package-mac.sh，可尝试构建未签名 TransportLab.ipa。它不能直接安装，需用自己的现有签名工具签署。优先用上面的 Xcode Run。手动工作流仅在获准推送并进入默认分支后才可从 Actions → Transport Lab unsigned iOS → Run workflow 运行。成功后在 Artifacts 下载 TransportLab-unsigned，解压取得 IPA。当前没有已验证的 IPA。

## 手机上操作

1. 若日常代理正在使用，不要为测试断开它。LocalDevVPN 对照需已安装且独立切换已获同意，否则用另一台测试机或标缺条件。没有已知目标时可清空地址点 Test connection，预期 noEndpoint。
2. 首先在已准备好的 LocalDevVPN 路径核对设置里的 Device IP。默认目标为 10.7.0.1，端口 62078。不要使用虚拟接口自身地址。若设置不同，直接修改输入框。只测试明确指向本人设备的路径。点击 Test connection，按需要确认本地网络权限。用 Retry 复测两次。
3. 在 Shadowrocket、ClashMi 或日常使用的其他代理已有回送路径上重复步骤 2。保持原规则。没有明确的设备目标时不猜测地址。即使代理内置 WireGuard，也只看协议应答。
4. L0 为候选。L2 表示 TCP 接通，若显示 invalid、interrupted 或 responseTimeout，协议未通过。只有 L3 matched 表示类型匹配，未证明设备身份或自签能力。配对错误时停止，不导入配对文件。切网后旧结果失效，重新确认目标后点 Retry。
5. 每组测试之间点 Clear logs。完成一组后先点 Copy sanitized diagnostics，粘贴到本地备忘录检查，只反馈路径类别、系统大版本、是否免费签名、等级、结果和耗时。无需地址、账户、日志原文以外的设备信息或截图。
