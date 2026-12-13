# 2026-12-13 · P00 实测

- /workspace 原有 library-files、scratch、shared，根目录无 Git 仓库。新建 Arca，git init -b main 成功。
- Debian 13 x86_64，Git 2.56.1，gh 2.46.0。Git 作者和邮箱已配置。gh auth status 显示 Rhodesen 已登录。
- GitHub API 网络检查 HTTP 200。最初建库请求因集成权限不足返回 403，后经用户确认改用现有公开仓库。
- 未找到 Xcode、Swift、xcodebuild、xcrun 或 idevice_id，无可用 iOS SDK、模拟器和 USB 设备通道。无工程，构建、源码静态分析、单元、集成、模拟器及真机测试未执行。产品能力均 UNVERIFIED。

- 初始提交 74e0769c8334957c0fa70bbda2c4796c104c3a99。文件清单精确匹配 16 项，均非空，文档相对链接有效。P00–P15、D00–D09 顺序完整，8 个任务编号唯一。
- git diff --cached --check、git fsck --full 通过。9 个忽略样例命中，共享工程文件及 Package.resolved 均未忽略。git status -sb 显示 main 干净，git remote 为空。

- 已验证替换前的完整备份。原 main 为 bfff6163e3581dd2ce625c208928bfcb9fb10ab3。公开提交使用 GitHub 隐私邮箱。
- 公开仓库 Rhodesen/arc-ios 的 main 已通过普通推送更新至 390df10，远程与本地哈希一致。当前树仅含 16 个 P00 文件，其他分支未改动。
