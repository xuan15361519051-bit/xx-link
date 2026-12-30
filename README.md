# XX Link

XX Link 是基于 [RustDesk 1.5.3](https://github.com/rustdesk/rustdesk/commit/95cca3f661f635b3cc85c04935fe8d96d8f432ef) 定制的远程桌面客户端。Windows x64 可发起和接受连接，Android arm64 可控制远程电脑。项目包含 Flutter 界面、Rust 原生核心、可选的 Python 账号及更新服务。

本仓库提供 Windows x64 和 Android arm64 的共享源码。默认构建社区版。已有正式版用户请继续使用原来的更新通道，社区版不继承正式版账号、设备绑定和本地数据。

| 项目 | 社区版 Community | 正式版 Official |
| --- | --- | --- |
| Windows 主程序及服务名 | `XXLinkCommunity` | `DeskLink` |
| Android 应用 ID | `com.desklink.app.community` | `com.desklink.app` |
| 链接协议 | `xxlinkcommunity://` | `desklink://` |
| 默认直连及局域网发现端口 | 21318 / 21319 | 21218 / 21219 |
| 账号 | 默认免登录，可接自建服务 | 保留既有登录和设备绑定 |
| 更新 | 默认关闭，可设独立源和通道 | 沿用原服务及 `stable` 通道 |

## 从社区版开始

1. 按[构建指南](docs/BUILD_AND_DEPLOY.md)准备工具链和匹配版本的桥接文件，构建 Windows 或 Android 客户端。
2. 在网络设置中填写自建 ID 服务器及其公钥，按需指定中继服务器。两端应使用匹配的服务配置。默认不提供账号、公共节点或官方更新服务。
3. 在 Windows 被控端确认本机 ID 和访问密码，在控制端按 ID 连接。可使用远程编程工具栏、触控板、文本发送和连接质量面板。Windows 被控端可在会话提示中断开来访连接。

不配置账号服务也能使用手动连接。需要集中管理设备时，参阅[自建账号服务指南](server/desklink-auth/README.md)。账号服务不替代 `hbbs` 和 `hbbr`。社区版 Windows 被控端暂不提供隐私模式，安装、升级和卸载不接管机器级共享打印驱动。

## 开发和维护

- [构建、版本升级及回退](docs/BUILD_AND_DEPLOY.md)
- [本地测试与升级验收](docs/TESTING.md)
- [安全问题反馈](docs/SECURITY.md)
- [上游署名与修改说明](NOTICE.md)及 [GNU AGPL 第 3 版全文](LICENCE)

`libs/hbb_common` 已随仓库跟踪。本仓库不含正式服务配置、生产密钥、用户数据或安装包。自建服务请使用独立的地址、证书和签名密钥。

本项目按 [GNU AGPL v3](LICENCE) 分发。项目源代码见 [XX Link](https://github.com/xuan15361519051-bit/xx-link)。再次分发前请设置与实际构建版本对应的源码链接，并保留上游及第三方署名。
