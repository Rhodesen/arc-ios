# Concept 03 · Library 审查稿

以用户本轮文字规范为准。原图未在当前仓库和附件中定位，不推断像素级一致。上一版预览不予验收。

- 纯程序 UIKit。DesignSystem 统一动态色、系统字体、间距、圆角、按钮、卡片、悬浮底栏、减弱动画和触觉。浅底 #F7F6F2，深底 #1C1E1B，主文字 #282C25，鼠尾草绿 #829B75，小字采用对比度更高的深色变体。
- 顶部 Arca 与头像。无重复 Library 标题、侧栏、搜索或标语。紧凑回环状态只反映只读验证结果。右侧 App IDs 管理注册额度，不与 Installed 设备安装名额合并。
- Installed 标题旁展示已知名额或额度未知，右侧 Refresh all。每项有图标、名称、有效期、细进度条、紧凑 Refresh。点行详情、长按系统菜单，不用三点。未接入续签时禁用所有续签操作。
- Containers 有数据时双列显示图标、名称和实例数，未实现时明确未开放。底部仅 Library、Spaces、Plugins，选中项有浅色胶囊，独立圆形加号。未开放功能不制造成功反馈。
- 头像进入 Apple Account、Signing & Certificates、App IDs、Refresh & Shortcuts、Settings、Diagnostics。账户未接入时不收集凭据，不提供假登录。诊断不暴露内部资源和开发操作。
- 默认界面禁止测试数据。仅模拟器专用 UITests/Review.swift 在显式 fixture 参数下提供标注样例。浅色、深色默认截图优先送审，用户批准后才能记录 USER_ACCEPTED。
