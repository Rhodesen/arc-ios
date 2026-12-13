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
