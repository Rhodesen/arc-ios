# P04-E1 · 独立认证安全测试

仅验证固定 isideload 源码的安全边界，未接入应用，无可用真实提供方。构造器只接受在私有模块中明确实现 LocalProvider 的适配器。标记 trait 本身不能约束未来适配器自行联网，接入前必须审计它的所有出口。当前只在测试中实现返回失败的适配器。禁止将上游 Report、请求或模型直接导出到 UI、崩溃报告或日志。

prepare.py 从指定 Git 对象生成临时 Rust 包，保留认证、2FA、开发者会话和 list_teams 所需模块，替换网络策略和响应处理。不执行上游构建脚本。固定源码或依赖变更须重新核对生成差异、报错和重定向路径。禁止将生成目录提交或当作正式认证引擎。

## 复现（Linux，Rust 1.100.1、Python 3、OpenSSL 3）

在此目录执行。仅获取开源源码和构建依赖需要联网。测试使用本机临时生成的自签 TLS 证书，与任何签名账户无关。测试用的请求在传输前拦截，TLS 负例只访问本机。

```bash
set -eu
work=$(mktemp -d)
git init -q "$work/source"
git -C "$work/source" fetch --depth=1 https://github.com/nab138/isideload.git aa13fece9b77eee5f16c682a1e36d3306a9befc9
python3 prepare.py "$work/source" "$work/check"
cargo fetch --manifest-path "$work/check/Cargo.toml" --target x86_64-unknown-linux-gnu --locked
CARGO_TARGET_DIR="$work/target" python3 test.py "$work/source"
```

网络白名单仅覆盖当前验证的两个主机，Apple 官方其他服务需按证据审核新增。禁用应用层代理和自动跳转，不改变系统网络设置。不得将离线断言或编译通过作为真实服务接受证据。
