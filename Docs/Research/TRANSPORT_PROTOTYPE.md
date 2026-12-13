# Arca Transport Lab · P02 测试卡

本地源码快照。iOS 构建待验证，无 IPA。无需更换、卸载自签工具或现有代理。不要发送账户、地址、配置、设备标识或截图。

## 在 Mac 上安装

1. 解压完整源码 ZIP，保留 Modules 和 Research 的相对位置。安装并首次打开 Xcode，按提示安装 iOS 平台。双击 Research → TransportPrototype → TransportLab.xcodeproj。顶部选择 TransportLab。工程沿用 Xcode 的平台设置，不确定产品最低版本。
2. 可先选择模拟器，点击三角形 Run 检查界面。命令行可选运行 Research/TransportPrototype/verify-mac.sh 做无签名模拟器构建。模拟器不能证明手机路径可用。
3. 用数据线连接自己的 iPhone，在手机确认信任。在 Xcode 设置的 Accounts 或 Apple Accounts 中自行登录。点击左侧蓝色工程图标，选择 TARGETS 下的 TransportLab → Signing & Capabilities，开启自动签名，Team 选自己的 Personal Team。若标识冲突，仅在本地副本将 Bundle Identifier 改成不含姓名的随机唯一值。
4. 顶部设备选 iPhone，点 Run。若系统要求，在手机设置 → 隐私与安全性 → 开发者模式中按提示启用并重启。仅信任自己的开发者签名。若构建失败，停止，记录脱敏错误类别。不要提交签名设置或完整构建日志。

## 手机上操作

1. 保持平时的代理状态。打开 Arca Transport Lab，先留空地址点 Test connection，预期 noEndpoint。仅在本人拥有且有明确文档的设备回环路径上测试。没有已知设备目标就停止，不猜地址。
2. 从现有路径提供方取得标为 Device IP 的设备对端，不填虚拟接口自身地址、代理服务器或订阅。仅支持 IPv4。预填端口仅针对传统 Lockdown，先确认路径支持此服务。点 Test connection，若出现本地网络提示，自行确认测试用途。用 Retry 连做三轮。可点 Cancel。进入后台或网络变化后先核对目标再 Retry，不在新网络自动发送。首版只提供一个明确授权目标，缓存仅在本次运行中使用。
3. L0 表示有候选。L1 随 L2 TCP 成功一起确认。L2 加失败原因表示协议未确认。L3 matched 仅表示类型匹配，身份、安装、续签均未验证。配对相关错误即停止，不导入任何文件。超时不能推断 VPN 未开启。
4. 保持日常代理，检查普通网络访问与 T02 能否同时工作。若原本就没有 VPN，可自行记录基线。**切换隧道或断网可能中断日常代理及其他连接**，未经单独同意不操作，优先另用测试机。
5. 有现成 LocalDevVPN 且已安排独立对照时，按其设置中的 Device IP 重复步骤 2。没有就标缺环境。WireGuard 分别使用已获授权且已配置回送 peer 的独立客户端、代理内置路径重复测试。只看到隧道图标不能证明回送。没有可信 peer 时标缺环境，不索取密钥、不关闭占用端口的其他工具。记录 peer 是否前台，Wi-Fi、蜂窝及经同意隔离外网的冷启动分别记录。只有确认外网确实不可用才能评价 T12。
6. 点 Copy sanitized diagnostics，只复制最近 12 条等级、固定结果和耗时，剪贴板限本机两分钟。检查后只分享这些行、用例编号、系统大版本、账户类型与测试条件类别。Clear logs 清除界面历史，手动清空地址栏，恢复授权测试前的环境。未测项注明缺少条件。
