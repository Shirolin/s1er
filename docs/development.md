# 开发指南

本地运行、Web 代理、编译期配置与常用脚本。贡献流程见 [CONTRIBUTING.md](../CONTRIBUTING.md)。

## 环境

- [Flutter SDK](https://docs.flutter.dev/get-started/install) `>=3.4`
- Dart SDK `>=3.4 <4.0`（随 Flutter 提供）
- Git
- Android：Android SDK 与 JDK 17
- iOS / macOS：macOS 与对应版本的 Xcode

```bash
git clone https://github.com/Shirolin/s1er.git
cd s1er
flutter doctor
flutter pub get
```

克隆后即可构建；麻将脸资源已入库于 `assets/emoticons/`，无需单独下载。

## 原生平台

```bash
flutter devices
flutter run -d <device-id>
```

原生端登录 Cookie 通过 `PersistCookieJar` 持久化，落盘内容使用 AES-256-GCM 加密，密钥保存在系统安全存储中。

## iOS 构建与运行

> **性能警告（置顶）**：`flutter run` 与 Xcode **Debug** 配置编译出的是 **debug 包**（Dart JIT、未优化、调试断言全开），iPhone 上滚动卡顿是**预期行为**，不代表应用真实性能。体验、回帖反馈与性能排查一律使用 **Release** 或 **Profile** 包。设置页「版本」一行会显示当前构建模式（`Debug` / `Profile` / `Release`），可先看这里确认装的是哪种包。

### 环境与签名

- macOS + Xcode 15+；工程最低支持 **iOS 13.0**（`IPHONEOS_DEPLOYMENT_TARGET`）。
- `ios/Podfile` **已入库**（锁定 `platform :ios, '13.0'`，与工程 target 一致；勿删，缺省时 CocoaPods 会赋 15.0 产生警告）；`Pods/` 与 `Podfile.lock` 由首次 `pod install`（`flutter build ios` 自动触发）生成，不入库。
- `ironpress` 依赖暂指向 git fork（xcframework 兼容性修复，见 AGENTS.md 已知约束）；首次 `flutter pub get` 会拉取该仓库。
- 真机签名：Xcode → `Runner` → Signing & Capabilities → 勾选 Automatically manage signing 并选择你的 Team。**免费个人 Apple ID 即可**真机安装（工程已是 `CODE_SIGN_STYLE = Automatic`，`DEVELOPMENT_TEAM` 不入库）。
- **CI**：`.github/workflows/ios-smoke.yml` 在 macOS 上跑 plist 回归测试 + `flutter build ios --no-codesign`，改动 `ios/**`、`lib/**`、`pubspec.*` 的 PR 自动触发——本地没有 Mac 也由它把关工程完整性。

### 构建命令

```bash
# 真机直接运行（体验用这个，不是 flutter run 默认的 debug）
flutter run --release -d <device-id>

# 性能排查（可连 DevTools 看 Performance overlay）
flutter run --profile -d <device-id>

# 产物构建：从 Xcode 打开后选择真机/模拟器 target 直接 Run，
# 或命令行出未签名包做冒烟（CI 同款）
flutter build ios --release            # 完整签名产物
flutter build ios --no-codesign        # 无签名冒烟，验证工程可构建
```

### 性能排查（回应「卡卡的」类反馈）

1. **先看构建模式**：设置 → 关于 → 版本行末尾的 `Debug` / `Release`。是 `Debug` 就先换 `--profile` 重测（`--release` 不注册下条的掉帧统计，无法复现日志）。
2. **帧率掉帧统计**：仅 debug / profile 注册，release 零开销。运行中若发生掉帧，App 会自动以 `[frame-timing]` 打一条聚合警告（每秒最多一条，仅掉帧秒出现，首行带当前路由归属）。入口：设置 → 关于 → **连点「版本」5 下** 打开 Talker 日志页。
3. **正文渲染打点**：编译时加 `--dart-define=BBCODE_PROFILE=true`，BBCode 解析 / Html 首帧耗时以 `[bbcode-profile]` 写入 Talker（App 内可见，无需连控制台）。
4. **系统级分析**：`flutter run --profile` 后打开 DevTools Performance overlay，区分 UI 线程（build）与 Raster 线程瓶颈。

### 已知限制

- `/forum/:fid`、`/thread/:tid` 使用无转场页面，iOS 边缘侧滑返回在这两个页面不生效（与帖子页横滑翻页手势冲突，见 AGENTS.md 已知约束）。
- 升级弹窗在 iOS 回退 GitHub 发布页（清单 `channels.ios` 为空时）；网盘/Play 入口仅 Android 展示。

## Web 开发代理

S1 接口不允许浏览器直接跨域访问。请先启动仅监听 `localhost` 的开发代理，再启动 Flutter Web。

Windows 可使用一键脚本（自动生成并向代理与 Flutter Web 注入同一会话 `PROXY_AUTH_TOKEN`）：

```powershell
pwsh -File scripts/start_dev.ps1
```

也可以分别启动两个进程，并在代理与 Flutter 编译参数中传入同一随机令牌：

```bash
# 终端 1：CORS / Cookie / 图片与图床代理
dart --define=PROXY_AUTH_TOKEN=replace_with_a_random_value run scripts/proxy_server.dart

# 终端 2：Flutter Web
flutter run -d chrome --dart-define=PROXY_AUTH_TOKEN=replace_with_a_random_value
```

无头环境可将第二条命令替换为：

```bash
flutter run -d web-server --web-port 8080 --web-hostname 0.0.0.0 \
  --dart-define=PROXY_AUTH_TOKEN=replace_with_a_random_value
```

代理默认监听 `http://localhost:19080`，并在所有路由（含 `POST /proxy/session/clear`）之前强制校验：

- `Host` 必须精确匹配环回地址与绑定端口（`localhost:<port>`、`127.0.0.1:<port>`、`[::1]:<port>`）；
- 携带 `Origin` 时必须匹配 `http://localhost[:<port>]`，且拒绝 `Sec-Fetch-Site: cross-site`；
- 默认启用 `X-S1-Proxy-Token` 校验（常量时间比较）；未设置 `PROXY_AUTH_TOKEN` 时会生成进程内随机令牌，拒绝未认证请求。

仅在遗留本地开发流程中确需跳过 token 校验时，才可显式传入 `--define=PROXY_ALLOW_INSECURE_NO_AUTH=true`（不推荐）：

```bash
dart --define=PROXY_ALLOW_INSECURE_NO_AUTH=true run scripts/proxy_server.dart
```

> [!WARNING]
> 该代理仅用于本地开发：Cookie 保存在进程内存中，进程结束后即丢失。不要将它暴露到公网，也不要把真实账号、密码、Cookie 或 token 提交到仓库。代理默认强制校验 `X-S1-Proxy-Token` 与 `Host`/`Origin`，请避免长期使用 `PROXY_ALLOW_INSECURE_NO_AUTH=true`；`/img-proxy` 仅转发论坛图域与 `p.sda1.dev`。

## 配置（`--dart-define`）

应用配置通过 `--dart-define` 在编译期注入，定义集中在 `lib/config/env_config.dart`。

| Key | 默认值 | 说明 |
|---|---:|---|
| `TALKER_ENABLED` | `true` | 是否启用 Talker |
| `TALKER_LOG_LEVEL` | `error` | `error` 仅记录错误，`all` 记录全部请求与响应 |
| `TALKER_MAX_HISTORY` | `500` | 日志历史条数上限 |
| `BBCODE_PROFILE` | `false` | 正文 BBCode parse / Html build 耗时打点（滑动卡顿排查）；输出到控制台与 Talker |
| `PROXY_PORT` | `19080` | Web 代理端口；代理与 Flutter 端必须一致 |
| `PROXY_AUTH_TOKEN` | 空 | Web 代理共享访问令牌；代理默认强制校验（未设时自动生成随机令牌），需与 Flutter 端保持一致 |
| `PROXY_ALLOW_INSECURE_NO_AUTH` | `false` | 仅 `scripts/proxy_server.dart` 可用：显式关闭本地代理 token 校验（仅限遗留本地开发） |
| `CONNECT_TIMEOUT` | `20` | 连接超时，单位为秒 |
| `RECEIVE_TIMEOUT` | `30` | 响应超时，单位为秒 |
| `SEND_TIMEOUT` | `30` | 发送超时，单位为秒 |
| `IMAGE_UPLOAD_TIMEOUT` | `120` | 外链图床上传超时（Web `/ext-upload` 同步），单位为秒 |
| `UPDATE_MANIFEST_URL` | jsDelivr CDN `docs/release/latest.json` | 应用升级清单主 URL（须可公开访问；并发备用 GitHub raw） |
| `DISTRIBUTION` | `github` | 分发渠道：`github` / `play`（影响升级 CTA） |
| `UPDATE_ALLOW_LOCAL_HOST` | `false` | **仅 debug/profile**：允许升级下载走本地 http 环回主机，用于本地端到端测试覆盖更新；release 恒不生效 |
| `SENTRY_DSN` | 空 | 非空时启用 Sentry；详见 [Sentry 设置](sentry-setup.md) |
| `SENTRY_TRACES_SAMPLE_RATE` | `0` | 性能采样 0–1；默认仅错误 |
| `SENTRY_DEBUG_UPLOAD` | `false` | debug 是否实际上传（防本机刷配额） |

示例：

```bash
flutter run -d chrome \
  --dart-define=TALKER_LOG_LEVEL=all \
  --dart-define=TALKER_MAX_HISTORY=1000
```

如需修改代理端口，代理进程也必须使用相同的编译期定义：

```bash
dart --define=PROXY_PORT=19081 run scripts/proxy_server.dart
flutter run -d chrome --dart-define=PROXY_PORT=19081
```

代理还会读取 `S1_UPSTREAM_PROXY`，并依次兼容常见的 `HTTPS_PROXY`、`HTTP_PROXY` 与 `ALL_PROXY` 进程环境变量。

## 常用脚本

| 脚本 | 用途 |
|---|---|
| `scripts/start_dev.ps1` | 在 Windows 启动本地代理和 Chrome 开发环境 |
| `scripts/proxy_server.dart` | Web 开发用 CORS、Cookie、图片与图床代理 |
| `scripts/watch_proxy.ps1` | 监听代理文件变更并自动重启 |
| `scripts/download_emoticons.dart` | 从 s1emoticon GitHub Release 按 `download_list.txt` 导入；见 `ATTRIBUTION.md` |
| `scripts/audit_m3.dart` | 扫描 Material Design 3 合规问题 |
| `scripts/audit_cursors.dart` | 扫描可点控件是否走 `S1InkWell` 或显式 `mouseCursor`（桌面/Web 指针策略） |
| `scripts/sync_app_icons.dart` | 按 `AppIconCatalog` 生成 Android/iOS 交替启动器图标；iOS Info.plist 只做 `APP_ICON_ICONS` 标记区间替换（缺标记拒绝写入，纯函数 `scripts/ios_info_plist_patch.dart`，回归测试 `test/ios_info_plist_test.dart`）；规则见 [启动器图标](app-icons.md) |
| `scripts/gen_windows_icon.dart` | 从黑底成品图生成 Windows `app_icon.ico`（无运行时切换） |
| `scripts/build.ps1` | Windows 交互式构建菜单；Release 项需要维护者签名配置 |
| `scripts/release.ps1` | 发版分步：bump / 本机构建 / 建空 Release /（可选）CLI 上传 / 写 `latest.json`；见 [发版说明](release/README.md) |

启动器图标（黑/白 solid-plate vs 成品主题图如 xb2）：见 [启动器图标](app-icons.md)。改 catalog 或 branding 后务必跑 sync 并提交生成资源。

麻将脸维护：原 png/gif **已入库**于 `assets/emoticons/`（不转 WebP）。包定义见 `packs.json`，下载清单见 `download_list.txt`，来源声明见 [`ATTRIBUTION.md`](../assets/emoticons/ATTRIBUTION.md)。维护脚本从 [kawaiidora/s1emoticon](https://github.com/kawaiidora/s1emoticon) 的 **GitHub Release zip** 按清单导入（该仓当前**无 LICENSE**，仅致谢再分发）；勿进 CI、勿扫论坛 CDN。

## 宣传站

产品介绍页源码在 [`site/`](../site/)，经 GitHub Actions 部署到 GitHub Pages：

- 站点地址：[https://shirolin.github.io/s1er/](https://shirolin.github.io/s1er/)
- 本地预览：在仓库根目录执行 `npx --yes serve site`（或任意静态文件服务器指向 `site/`）

**首次启用**：仓库 Settings → Pages → Build and deployment → Source 选择 **GitHub Actions**。之后推送 `main` 上 `site/**` 的变更（或手动运行 workflow「Deploy site to GitHub Pages」）即可更新站点。

**Cloudflare Pages 镜像**：站点经 CF Pages **原生 Git 集成**自动部署（每次推送的 "Cloudflare Pages" check 即其部署结果），无需配置仓库 secret；构建配置见 [`wrangler.jsonc`](../wrangler.jsonc)（`pages_build_output_dir: ./site`），`_headers` / `_redirects` 由 CF Pages 生效。

宣传站截图为 `site/assets/screenshots/*.webp`；源图 PNG（含中文文件名）保留在 [`assets/screenshot/`](../assets/screenshot/)。

## 论坛接口探测

对真实论坛接口做手动探测时，请控制频率并优先使用游客只读接口；勿对真实账号循环登录或高频写操作。`S1HttpClient` 内置每秒最多 2 个请求的限速，不要绕过。

## 构建提速建议（Windows）

- 项目已在 `windows/CMakeLists.txt` 开启 MSVC `/MP` 多核编译，并在 `android/gradle.properties` 开启 Gradle 并行与构建缓存。
- 建议将以下目录加入 **Windows Defender 排除项**，可显著降低大量小文件读写时的实时扫描开销：
  - 本仓库 `build\` 目录
  - `%USERPROFILE%\.gradle`
  - `%LOCALAPPDATA%\Pub\Cache`
- 如需在本地构建 Windows 版，`flutter_inappwebview_windows` 依赖 `nuget.exe`（`winget install Microsoft.NuGet`）。
