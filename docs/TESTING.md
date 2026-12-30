# XX Link 本地测试

## 可重复的本地检查

构建环境及所需的桥接文件见[构建指南](BUILD_AND_DEPLOY.md)。以下步骤不上传文件或登记更新。请串行运行，避免同一工作区的缓存和中间产物相互覆盖。

```powershell
.\scripts\test-build-profiles.ps1
python -B -m unittest discover -s server/desklink-auth/tests
python -B -m unittest discover -s scripts -p 'test_*.py'

# 从已经初始化 Flutter 环境的终端执行
Push-Location flutter
try {
    flutter test --no-pub --concurrency=1
    flutter test --no-pub --concurrency=1 --dart-define=DESKLINK_EDITION=official --dart-define=DESKLINK_AUTH_BASE_URL=https://auth.example.invalid/xx-link --dart-define=DESKLINK_UPDATE_BASE_URL=https://auth.example.invalid/xx-link --dart-define=DESKLINK_UPDATE_CHANNEL=stable --dart-define=DESKLINK_AUTO_UPDATE=true
} finally {
    Pop-Location
}
```

正式版 Flutter 测试使用示例域名和测试替身。正式构建脚本会拒绝这组地址。不要在正式工作区用测试地址替换私有配置。测试服务端迁移时使用[迁移说明](../server/desklink-auth/README.md)和独立数据库副本。

Windows 端在已配置工具链的独立副本中，分别用 `official` 和 `community` 执行以下两组测试。Rust 原生构建和 Flutter 构建共用目录，请先等其他构建完成。

```powershell
. .\scripts\env.ps1
$env:DESKLINK_EDITION = 'community'
cargo test --locked --release --features flutter,hwcodec,vram --lib -- --test-threads=1 'platform::windows::update_rollback::' 'platform::windows::verified_update::' 'platform::windows::installer_shell::tests::' 'privacy_mode::tests::edition_' 'lang::test::' 'select_windows_direct_bind_addr_' 'client::direct_upgrade::tests::' 'tailscale_direct_addr_only_binds' 'update_hash::tests::' 'updater::artifact::tests::' 'updater::download::tests::'
cargo test --locked --release -p hbb_common --lib -- --test-threads=1 test_desklink_defaults test_zero_public_server_fallback
```

Android 本机单元测试可在完成对应版别 Debug 构建后执行。`processReleaseMainManifest` 生成的是合并清单，分 ABI 的最终版本号应以 `aapt2 dump badging` 读取 APK 为准。

```powershell
. .\scripts\env.ps1 -Android
$env:DESKLINK_EDITION = 'community'
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("DESKLINK_EDITION=$env:DESKLINK_EDITION"))
Push-Location flutter\android
try {
    .\gradlew.bat --no-daemon --max-workers=2 -Ptarget-platform=android-arm64 "-Pdart-defines=$encoded" :app:testDebugUnitTest :app:processReleaseMainManifest
} finally {
    Pop-Location
}
```

## 在隔离环境验收升级

1. 在一次性 Windows 虚拟机和测试手机上安装原 1.6.3，使用独立测试账号和自建服务器。记录设备 ID、已有设备、收藏、登录状态、固定密码与免密状态。记录服务、协议处理程序和安装目录，不在验收记录里保存密码或令牌。
2. 保留旧安装及数据，在两边分别测试旧 Android 控制新 Windows、新 Android 控制旧 Windows。新正式包必须使用递增版本和原签名。核实登录恢复、绑定、免密、连接、断线重连、剪贴板与文件传输。
3. 加装社区版，分别检查数据目录、服务、协议、默认端口和登录状态。只操作社区版设置，重启并卸载社区版后，确认正式版服务、配置、密码、打印与隐私模式仍可使用。
4. 用隔离更新服务分别验证取消授权、损坏下载、安装失败恢复以及更高版本修复包。正式发布前由维护者复核源码下载内容和归档摘要。保留上一版安装包与更新记录，首次推送建议使用非强制更新。
5. 如果探测异常，停止继续推送并核对之前的通道记录。已经升级的设备使用更高版本修复，不要求用户清空数据或卸载。服务端若另行迁移，只用配对的数据库备份和原密钥回退。
