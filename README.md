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
| 更新 | GitHub Releases，`community-stable` 通道 | 沿用原服务及 `stable` 通道 |

## 从社区版开始

1. 从 [GitHub Releases](https://github.com/xuan15361519051-bit/xx-link/releases/latest) 下载 Windows x64 安装包、便携包或 Android arm64 APK，也可以按[构建指南](docs/BUILD_AND_DEPLOY.md)编译。
2. 在两端首页点击“配置 ID / 中继服务器”，填写自建服务器地址和对应的公钥，测试连接后点“确认”。默认不提供账号或公共远控节点。
3. 在 Windows 被控端确认本机 ID 和访问密码，在控制端按 ID 连接。可使用远程编程工具栏、触控板、文本发送和连接质量面板。Windows 被控端可在会话提示中断开来访连接。

不配置账号服务也能使用手动连接。需要集中管理设备时，参阅[自建账号服务指南](server/desklink-auth/README.md)。账号服务不替代 `hbbs` 和 `hbbr`。社区版 Windows 被控端暂不提供隐私模式，安装、升级和卸载不接管机器级共享打印驱动。

## 社区版更新

**1.6.3 用户需要手动升级一次。** Windows 安装版用新版安装包覆盖，便携版可将新版 ZIP 解压到新目录。安卓请使用同一来源、相同签名的新版 APK 覆盖安装。无需先卸载。

从 1.6.4 起，社区版启动后自动检查 GitHub Releases，运行期间每 6 小时检查一次。发现新版本后自动下载安装包并校验大小和 SHA-256，点“立即安装”后才启动安装流程。Windows 便携版使用安装程序升级，想保留便携方式请自行下载 ZIP。也可以在 Windows 设置或安卓“我的”中手动检查更新。

## 开发和维护

- [构建、版本升级及回退](docs/BUILD_AND_DEPLOY.md)
- [本地测试与升级验收](docs/TESTING.md)
- [安全问题反馈](docs/SECURITY.md)
- [上游署名与修改说明](NOTICE.md)及 [GNU AGPL 第 3 版全文](LICENCE)

`libs/hbb_common` 已随仓库跟踪。本仓库不含正式服务配置、生产密钥、用户数据或安装包。自建服务请使用独立的地址、证书和签名密钥。

本项目按 [GNU AGPL v3](LICENCE) 分发。项目源代码见 [XX Link](https://github.com/xuan15361519051-bit/xx-link)。再次分发前请设置与实际构建版本对应的源码链接，并保留上游及第三方署名。
