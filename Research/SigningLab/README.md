# P05 独立签名实验

保持 P04 签名团队、Bundle ID 与钥匙串访问组，覆盖安装且不卸载。优先通过桥接冻结 D13 的可信设备服务（RP 握手 + CDTunnel + RSD + Lockdown `UniqueDeviceID`）确认本机真实 UDID，并支持单设备、多设备及无设备列表的宿主描述文件；仅在 D13 不可用且宿主描述文件恰好包含单一有效 UDID 时回退，无法唯一确认时安全停止，拒绝将 ECID、序列号或配对 UUID 误认为 UDID。IPA 导入采用专属 `com.apple.itunes.ipa` 类型与复制模式，并支持“文件 → 打开方式”经 Scene URL 传入 IPA 与配对文件。只用信任且有权签名的 IPA。首次测试使用内置自有 Probe。导出内容包含设备标识和证书，应选择「我的 iPhone」，不要上传。

- 确认前仅预检。审核证书、设备、App ID 及团队描述文件影响后一次确认；写入前再同步。只读检查只针对原生开发者资源，不计算安装名额。记录匹配私钥及注册结果，网络异常重新预检，禁止擅自撤销或自动重发未知结果的 CSR。
- 本机 Keychain 分别保存私钥、证书和已验证描述文件，不同步。主 ID 由团队与源 ID 稳定映射，扩展继承后缀。仅按当前映射复用，不接管其他命名空间。只接受基本开发权限，拒绝加密、共享钥匙串、App Groups 和未知高级权限。限制单架构 arm64、单主包、最多 31 个直接扩展、256 MiB 输入、512 MiB 展开、128 MiB 单文件、12000 项。当前不适用于任意不可信二进制。
- Linux 复现使用 Swift 6、Clang、ld64.lld-19、OpenSSL 3、zlib、Python 3。从 DEPENDENCIES 固定 zsign 导出干净 src 到临时目录，在该目录以 CC=gcc CXX=g++ FLAGS=-O0 运行 bash "$lab/native.sh"。用 g++ "$lab/NativeTest.cpp" libsign.a -lcrypto -lz -o test 运行测试；回实验目录运行 bash offline.sh "$临时目录"。generate.py 接收 P04 固定源码 Git 目录和全新输出目录，在输出中运行 cargo test --locked --lib consent_and_no_revocation。真机包见 signing-lab.yml。
