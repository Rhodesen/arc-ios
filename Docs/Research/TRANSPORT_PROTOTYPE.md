# Arca Transport Lab · iPhone 测试卡

在 iPhone 浏览器登录 GitHub，从成功的 Transport Lab unsigned iOS 构建页面下载 Arca-TransportLab-P02-unsigned。用「文件」解压 ZIP，取出 Arca-TransportLab-P02.ipa。此文件未签名，需导入已有自签工具自行签名安装。无需 Mac，不要上传签名材料。

## 手机上操作

1. 若日常代理正在使用，不要为测试断开它。LocalDevVPN 对照需已安装且独立切换已获同意，否则用另一台测试机或标缺条件。没有已知目标时可清空地址点 Test connection，预期 noEndpoint。
2. 首先在已准备好的 LocalDevVPN 路径核对设置里的 Device IP。默认目标为 10.7.0.1，端口 62078。不要使用虚拟接口自身地址。若设置不同，直接修改输入框。只测试明确指向本人设备的路径。点击 Test connection，按需要确认本地网络权限。用 Retry 复测两次。
3. 在 Shadowrocket、ClashMi 或日常使用的其他代理已有回送路径上重复步骤 2。保持原规则。没有明确的设备目标时不猜测地址。即使代理内置 WireGuard，也只看协议应答。
4. L0 为候选。L2 表示 TCP 接通，若显示 invalid、interrupted 或 responseTimeout，协议未通过。只有 L3 matched 表示类型匹配，未证明设备身份或自签能力。配对错误时停止，不导入配对文件。切网后旧结果失效，重新确认目标后点 Retry。
5. 每组测试之间点 Clear logs。完成一组后先点 Copy sanitized diagnostics，粘贴到本地备忘录检查，只反馈路径类别、系统大版本、是否免费签名、等级、结果和耗时。无需地址、账户、日志原文以外的设备信息或截图。
