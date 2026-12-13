# 候选边界 · UNVERIFIED

每行给出候选接口与测试观察点。调用者定义窄协议，AppCore 组装实现。依赖仅沿表中方向，禁止反向引用和循环。各层按需使用底层安全、存储和诊断接口，测试时替换为内存实现。

模块 | 输入 → 输出及测试重点 | 业务依赖
---|---|---
AppCore | 用户意图 → 用例结果，取消传播 | 各用例、DesignSystem
DesignSystem | 视图状态 → UIKit 事件，动态字体 | 无
RefreshKit | 到期列表 → 执行报告，时钟与重试 | NativeAppKit
NativeAppKit | 安装请求 → 安装状态，失败回滚 | SigningKit、DeviceKit
SigningKit | 包与额度快照 → 签名计划和产物，扩展超额 | AuthKit、PackageKit
AuthKit | 授权请求 → 会话引用，过期失效 | 无
DeviceKit | 设备请求 → 服务结果，配对失效 | TransportKit
TransportKit | 候选路径 → 协议验证结果，超时与误判 | 无
PackageKit | 归档 → 清单或新版本，拒绝越界路径 | 无
RuntimeKit | 实例标识 → 生命周期事件，隔离与恢复 | PackageKit、InjectionKit
InjectionKit | 插件清单 → 兼容决策，默认禁用未知项 | PackageKit
StorageKit | 实例键 → 数据快照，迁移中断 | 无
SecurityKit | 访问请求 → 受限引用，拒绝越权 | 无
DiagnosticsKit | 事件 → 脱敏记录，敏感字段丢弃 | 无

P08 前按验证需要逐项试验。逻辑边界不保证进程隔离。
