# P02-C · TESTING

D1 四次 L2 首字节前 EOF，同代理 SideStore 正常，实际协议模式未知。[D2 构建号 3](https://github.com/Rhodesen/arc-ios/actions/runs/49094310408/artifacts/16667139110) 等待同路径复测。关注 beforeSend 与 header，并只核对 SideStore 的 Active Protocol 名称。若两者协议不同，先与用户确认远程配对验证边界，不进入 P03。
