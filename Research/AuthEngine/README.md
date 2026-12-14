# P04 · 独立账户测试

[isideload MIT 固定源码](https://github.com/nab138/isideload/tree/aa13fece9b77eee5f16c682a1e36d3306a9befc9/isideload/src) 由 prepare.py 与 v3.py 生成最小子集。无上游全局引擎、代理、默认服务、存储或错误输出。保留 MIT 声明，构建时从锁定依赖汇总 Notices.txt。未复制 Zeus 或 SideSign 代码。仅独立测试，勿覆盖 D13。

## 辅助服务

默认候选 ani.sidestore.io 来自 [SideStore 维护目录](https://github.com/SideStore/anisette-servers/commit/9a820e17271e3753e2fd86b5fee143ee99cff8b9)，与 Mac 条目同属 kind 2。V3 元数据实测 200，声明 Mac；无法远程证明物理平台。目录面向 SideStore，公开可达与目录许可不保证任意应用批量使用权、留存政策、配额或 SLA。限用户明确同意后的个人测试，正式推广前核准运营方条款。不使用 Zeus 私有接口。

- 仅接受单个 HTTPS 域名源，可带端口，无路径、密钥、查询或跳转。用户同意后检测元数据，503 等两秒仅重试一次。HTTPS 请求 30 秒，WSS 注册 45 秒，验证码输入每次 120 秒，整次操作五分钟。服务失败不切换。未启用额外材料再同步。
- provider.rs 独立客户端只读取公开平台声明、提交随机注册标识与 adi_pb。注册 WebSocket 仅发送随机标识、Apple 返回的 spim 和 ptm/tk 注册交换字段。tk 属设备注册，不是开发者令牌。运营方可见 IP、时间，能关联请求。不要使用不可信地址。
- policy.rs 只允许 Apple 的两个 HTTPS 主机。登录与验证码验证由固定认证库直接对 Apple 完成。bridge.rs 只输出阶段编号、白名单错误码和本机结果，不向诊断输出原文。401、503 必须结合失败阶段判断。-80046 不证明账户或平台被永久限制。
- Lab.swift 仅在团队响应可解析后保存令牌、账户标识、服务地址和注册材料，设备解锁可读、不可同步。密码与验证码不落盘。启动重查团队，记录存在不算登录成功。仅首个团队请求三个列表，不读取私钥，不创建、吊销或改写资源。未返回明确会员信息则类型未知。换服须先清除本机记录，再同意新地址。

## 复测

固定源 Git 目录记为 SOURCE。在本目录执行 python3 prepare.py "$SOURCE" "$work/check"，在新目录 cargo fetch --locked 后返回本目录执行 python3 test.py "$SOURCE"。测试只访问本机临时 TLS 服务，不输入账户。iPhone 走 auth-check.yml 手动构建，不上传编译日志、钥匙串或测试凭据。仅用可信本地工具签名并核对来源，切勿向他人发送验证码、账户或完整截图。
