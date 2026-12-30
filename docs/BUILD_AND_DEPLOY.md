# XX Link 构建与升级指南

两版使用同一份源码、协议和版本号。配置在编译期确定。日常开发默认生成社区版。正式版只在具备原配置和签名材料的受控工作区构建。以下命令在仓库根目录的 Windows PowerShell 5.1 中执行。

## 1. 准备工具链

| 组件 | 已使用的版本或来源 |
| --- | --- |
| Windows | Visual Studio 2022 Build Tools，MSVC x64 和 Windows SDK，CMake |
| Rust | 1.75.0，`x86_64-pc-windows-msvc`、`aarch64-linux-android`，cargo-ndk，LLVM 15.0.6 |
| Flutter | 3.24.5，仓库内下拉菜单补丁，匹配的 Flutter Rust Bridge 1.80.1 生成文件 |
| 原生依赖 | vcpkg 的 `x64-windows-static` 和 `arm64-android`，见根目录 `vcpkg.json`。仅 Windows 正式版需要匹配的 WindowInjection.dll，可用 `setup-toolchains.ps1 -Edition official` 检查 |
| Android | JDK 17、Android SDK / Build Tools 36.0.0、NDK 28.2.13676358，arm64 OpenSSL 3.5.4、libsodium 1.0.18 |
| 包装与验证 | Python 3.11+、Brotli、Git。账号服务只需 Python 标准库 |

[环境脚本](../scripts/env.ps1)从环境变量和当前用户目录定位工具链。可指定 `DESKLINK_TOOLCHAIN`、`DESKLINK_FLUTTER_ROOT`、`DESKLINK_VCVARS`、`DESKLINK_WINDOW_INJECTION_DLL`、`VCPKG_ROOT`、`JAVA_HOME`、`ANDROID_HOME`、`ANDROID_NDK_HOME` 和 `LIBCLANG_PATH`。Android 原生依赖目录默认为 `$env:DESKLINK_TOOLCHAIN\android-arm64-deps\` 下的 `openssl` 和 `libsodium`。

```powershell
.\scripts\setup-toolchains.ps1
.\scripts\test-build-profiles.ps1
```

第一条检查完整的双平台工具链。需要应用 Flutter 补丁或解析 Dart 依赖时，可分别添加 `-ApplyFlutterPatch` 和 `-RunPubGet`。构建脚本使用 `--no-pub`。已有依赖缓存时可在 `flutter` 下执行 `flutter pub get --offline`。

公开快照已附带本版本使用的 Flutter Rust Bridge 1.80.1 生成源码。Windows 和 Android 构建直接使用 `src/bridge_generated.rs`、`src/bridge_generated.io.rs`、`flutter/lib/generated_bridge.dart` 和 `flutter/lib/generated_bridge.freezed.dart`。修改原生接口时，请按照[桥接构建定义](../.github/workflows/bridge.yml)的固定版本更新匹配的生成文件。不要混用其他版本的桥接文件。

Android 还需要 Gradle Wrapper。仓库中已有固定版本的 [gradle-wrapper.properties](../flutter/android/gradle/wrapper/gradle-wrapper.properties)。如果检出目录缺少启动脚本和 Wrapper JAR，可用本机安装的 Gradle 8.11.1 在空目录中生成它们。以下命令在仓库根目录运行，保留原有的版本配置。

```powershell
$wrapper = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $wrapper | Out-Null
New-Item -ItemType File -Path (Join-Path $wrapper 'settings.gradle') | Out-Null
gradle --project-dir $wrapper wrapper --gradle-version 8.11.1 --distribution-type all
if ($LASTEXITCODE -ne 0) { throw 'Gradle Wrapper generation failed' }
Copy-Item -LiteralPath "$wrapper\gradlew", "$wrapper\gradlew.bat" -Destination .\flutter\android\
Copy-Item -LiteralPath "$wrapper\gradle\wrapper\gradle-wrapper.jar" -Destination .\flutter\android\gradle\wrapper\
```

本机 SDK、预编译工具链、正式配置和签名都需分别准备。社区版无需正式版的任何私有配置。

## 2. 默认社区版

```powershell
.\scripts\build-windows.ps1
.\scripts\build-android.ps1 -DebugOnly
# 只在首次生成自己的社区发行密钥时运行，随后备份这对文件
.\scripts\gen-android-keystore.ps1
.\scripts\build-android.ps1 -Edition community -ReleaseOnly
```

- Windows 输出在 `dist\windows\XXLinkCommunity-<版本>-windows-x64-*`。便携目录、ZIP、自解压 EXE 及构建清单同目录。仅测试便携目录时可加 `-SkipSetupExe`。
- Android 输出在 `dist\android\XXLinkCommunity-<版本>-arm64-v8a-*`。Debug 包名额外带 `.debug`。发行版使用 `flutter/android/community-key.properties` 指向独立密钥。生成脚本只创建社区版密钥，已有文件不覆盖，缺失其中一个时停止。已分发社区版也应持续使用原社区密钥。
- 同一工作区一次只能运行一个构建脚本。脚本独占 `dist/.build.lock` 并固定当前仓库的 Cargo 产物目录。不要在同一个工作区同时调用底层 Flutter、Cargo 或 Gradle 命令。并行构建应使用独立检出目录。
- 社区版默认使用 `config/community.json`，账号地址留空，更新从本项目的 GitHub Releases 获取。自建版本请复制为 `config/community.local.json`。可以单独设置 `authBaseUrl`。若使用自己的签名或分发渠道，应将 `updateBaseUrl` 清空且将 `autoUpdate` 设为 `false`，或改为自己的更新服务。自建服务仍提供 `/api/v1/updates/latest`，设置 `autoUpdate=false` 后仅手动检查。社区通道不能使用 `stable`。
- 服务地址采用 HTTPS，不在 URL 中写账号、密码、查询参数或片段。社区版本机调试可使用 `-AuthBaseUrl http://127.0.0.1:18443`。自签名 TLS 只接受显式启用的回环调试。开发机和手机的回环地址各指向设备自身。
- Windows 社区版独立使用 `XXLinkCommunity` 服务、数据目录、IPC、窗口类、安装路径和 URI。原隐私窗口组件按全局类名工作，旧正式版无法识别窗口归属，故社区被控端不启用隐私模式。社区安装和卸载流程不移除正式用户可能仍在使用的打印驱动、证书和虚拟显示驱动。

### 发布社区版更新

1. 使用新的三段版本号和递增的构建号。同步修改 `flutter/pubspec.yaml`、两个 Cargo 包的版本和锁文件。使用同一个干净提交构建 Windows x64 和 Android arm64，保留上一版安卓社区签名。检查包名、证书、Windows 产品身份和两个构建清单中的提交号。
2. 用 Python 3.11 或更高版本从两个构建清单生成更新文件。下面的命令只读取本地成品，两个 JSON 旁边应分别有对应的安装器和 APK。

```powershell
$v = '1.6.4'
python scripts/community_update.py --windows "dist/windows/XXLinkCommunity-$v-windows-x64.json" --android "dist/android/XXLinkCommunity-$v-arm64-v8a.json" --output dist/community-update.json --notes "本次更新说明"
```

3. 在本仓库创建指向该提交的 `v1.6.4-community` 标签和 Release 草稿。上传 EXE、ZIP、APK、`community-update.json` 和校验清单 `SHA256SUMS.txt`，核对内容后再公开并设为 Latest。每个新版本使用新标签。不要上传本地配置、原始构建记录或签名材料。
4. 匿名下载[最新更新清单](https://github.com/xuan15361519051-bit/xx-link/releases/latest/download/community-update.json)，核实版本、文件名和摘要。客户端从固定仓库按版本下载 EXE 或 APK，每次跳转仅允许相应的 GitHub 地址。清单和安装包同由 GitHub 提供，请保护仓库发布权限。新版本安装前会再次校验文件，安卓还会核对包名和签名。

1.6.3 未内置更新源，需要先手动升级一次。网络暂时不可用时可继续远控，恢复后可手动检查。若需撤回有问题的版本，请先将已验证的社区版 Release 设为 Latest，随后发布版本号更高的修复包。客户端不自动降级。

## 3. 正式版延续现有用户

**不要让现有用户卸载重装、清空目录、重新绑定设备或改装社区版。** 两个版本独立安装，默认不互导账号、密码或配置。团队应持续保存原正式配置、Android 私钥及密码、后端密钥及数据库一致性备份。

1. 从受控备份恢复被忽略的 `config/official.local.json`。字段见 [official.example.json](../config/official.example.json)。示例域名会被拒绝。必须保持 `appName=DeskLink`、原认证和更新服务、`updateChannel=stable`、`autoUpdate=true`。缺配置、错服务、命令行覆盖或放宽 TLS 均会终止构建。已迁移的私有工作区无需重复复制示例。
2. Android 发行包继续使用 `flutter/android/key.properties` 及它指向的原正式密钥。Gradle 在签名前核对证书，构建后再次用 apksigner 检查。任何生成社区密钥的操作均不能恢复遗失的正式密钥。仅调试可用 `-DebugOnly`，Debug 签名不能验证正式覆盖安装。
3. 同步更新个人页和更新服务中的版本回退值，以及 `Cargo.toml`、`libs/portable/Cargo.toml`、相应的 `Cargo.lock` 条目和 `flutter/pubspec.yaml`，保留三段数字版本号。Windows 取 `+N`，Android arm64 取打包工具实际产生的 `2000 + N`，不得重复加偏移。现有基准为 1.6.3、78 和 2078。双端一起发布时保持版本和构建号递增，Android 的 versionCode 必须比已发布的值大。单独登记 Windows 时先比较版本号，同版本才比较构建号，沿用原有规则。Android 脚本将 `N` 限制为 1 至 999，接近上限前需另行规划 ABI 编号。
4. 在同一个干净的发布提交上串行构建。Windows 正式版请用脚本和输出目录内的 `DeskLink.exe`，Flutter 直接运行可能按 CMake 中的默认社区目标查找文件。

```powershell
.\scripts\build-windows.ps1 -Edition official
.\scripts\build-android.ps1 -Edition official -ReleaseOnly
```

正式版沿用 Windows `DeskLink.exe`、服务名、注册表、`%APPDATA%\DeskLink`、`desklink://` 和端口 21218/21219。Android 包名保持 `com.desklink.app`。旧客户端会话键、DPAPI、Android Keystore 别名、设备绑定和更新 API 不变。构建脚本不会替换任何已安装程序。相同版本号的本地打包会重写该版别的同名 `dist` 文件，重验旧包应使用隔离副本。

## 4. 只做本地验证

```powershell
python -B -m unittest discover -s server/desklink-auth/tests
python -B -m unittest discover -s scripts -p 'test_*.py'
python -B scripts/verify_release.py 1.6.3 --verify-only
```

第三条只读取完整的旧版 `dist` 归档及本地 SDK，可追加 `--platform windows` 或 `--platform android`。新版本去掉 `--verify-only` 并使用实际版本号可执行严格的离线发布前检查。该脚本本身不会上传或登记。**其他发布脚本中的同名选项会访问远端**。

- 构建清单记录版别、应用名、通道、版本、构建号、服务地址、源码地址、Git 提交及包摘要。它们和正式包一起留在私有 `dist`，不要将整个目录作为公共源码。
- 发布前填写可访问且匹配该版本的 `sourceUrl`，手工核对下载内容、许可和构建说明。空值只供私有验证。离线检查可拒绝明显占位地址，不能证明外网可达。脏工作区、无 Git 的副本、两端提交不一致、身份或摘要错误、旧版重发均不得发布。单平台热修复可单独核验该平台。
- 只有获准发布时才使用 `publish-cos.py`、`register-cdn.py` 或兼容入口 `publish-release.ps1`。所需连接参数由受控环境注入，包含 `XX_RELEASE_SSH_HOST`、`XX_RELEASE_SSH_USER`、`XX_RELEASE_SSH_KEY`、`XX_RELEASE_SERVICE_USER`、`XX_RELEASE_DB`。CDN 链路另需 `XX_RELEASE_CDN`、`XX_RELEASE_COS_BUCKET`、`XX_RELEASE_COS_REGION`、`XX_RELEASE_COS_ENV_FILE` 和 `XX_RELEASE_COS_MODULE`，直传链路另需 `XX_RELEASE_DIR`。私钥、对象存储凭据和远端文件均不随源码分发。
- 先核查安装包和下载完整性，再登记更新。原 `/api/v1/updates/latest` 仍按平台、架构、通道选择版本。默认非强制。登记后的探测失败会在记录未被他人改动时恢复之前的记录。发布进程中断、网络不可用或发现并发改动时，需比对快照再处理。撤回更新入口不会自动降级已安装用户，应另发更高版本的修复包。
- 正式登记只走上述发布脚本。自建服务的 `desklink_admin.py publish-release` 保留直接维护记录的能力，无法校验本机的正式构建清单、签名与源码版本，不要用它代替正式发布流程。
- 服务端可单独升级，先用 SQLite 一致性副本演练。旧配置不覆写，旧访问密钥不自动轮换。**不得直接套用新部署的 systemd 示例**。先确认服务与管理 CLI 能取得同一份原密钥，再按[服务端迁移说明](../server/desklink-auth/README.md)预览。显式迁移前保存数据库和密钥，回退时配对恢复。客户端双版本改造无需先迁移线上数据库。

## 5. 分发社区版

社区版默认链接到 [XX Link 源码仓库](https://github.com/xuan15361519051-bit/xx-link)。自行修改或打包分发时，在本地构建配置中将 `sourceUrl` 设为对应版本的公开 HTTPS 源码地址，优先使用可复核的提交或版本链接。请保留 [LICENCE](../LICENCE)、[NOTICE.md](../NOTICE.md) 和第三方署名，核对公开源码、构建依赖和分发版本是否匹配。

本仓库不启用上游自动发布、定时更新或推送构建任务。保留的可复用工作流仅供查阅或由其他工作流显式调用。生成的安装包、日志、数据库、账号配置和密钥均应留在源码分发目录之外。

`libs/hbb_common/tests/data/websocket-{cert,key}.pem` 是[上游公开的 WebSocket 本地测试夹具](https://github.com/rustdesk/hbb_common/tree/4cf6fa7278ee15e72b404a5c2cbeac16dbb468a1/tests/data)，仅用于自动化测试。禁止将这些文件用于部署或生产证书。
