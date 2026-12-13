# Arca

面向非越狱 iOS 的本地优先应用管理平台。P02 研究原型只验证通信。运行 `python3 Tests/local.py` 执行 Swift 主机测试。所有产品能力均 UNVERIFIED。

从[进度](Docs/PROGRESS.md)和[任务](Docs/TASKS.md)继续。参阅[产品范围](Docs/PROJECT.md)、[路线](Docs/ROADMAP.md)、[候选架构](Docs/ARCHITECTURE.md)与[测试记录](Docs/TEST_RESULTS.md)。许可证待定。

## iPhone 测试版下载

登录 GitHub 后打开 [Transport Lab 构建记录](https://github.com/Rhodesen/arc-ios/actions/workflows/transport-lab.yml)，选择最近一次带绿色对勾的构建，在底部 Artifacts 点击 **Arca-TransportLab-P02-unsigned**。下载 ZIP 后在「文件」中解压，使用现有自签工具签名安装 IPA。产物保留 7 天，过期后可手动重新构建。参阅[手机测试卡](Docs/Research/TRANSPORT_PROTOTYPE.md)。
