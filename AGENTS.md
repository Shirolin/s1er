# 项目宪法
# 本文件补充全局 GEMINI.md，相同条目以本文件为准。

## 项目信息

- **项目名称**：S1er（s1er）
- **核心目标**：第三方 Stage1st（S1）论坛客户端，基于 Flutter 构建，支持多平台运行
- **创建日期**：2026-07-07

---

## Shell 执行环境（Windows 本地）

> 本机脚本执行一律使用 PowerShell 7（`pwsh`），**禁止**用 Windows PowerShell 5.1（`powershell`）直接运行。

- `scripts/*.ps1`（`release.ps1` / `build.ps1` / `start_dev.ps1` / `watch_proxy.ps1` / `install_precommit.ps1`）统一用 `pwsh -File scripts/xxx.ps1` 调用，命令行/文档示例中不得出现 `powershell -File ...`。
- **原因**：PS 5.1 默认按系统 ANSI 编解码无 BOM 的 UTF-8 文件，会把中文读成乱码、写坏非 ASCII 字节；`$ErrorActionPreference='Stop'` 下把原生命令的 stderr（如 `gh: release not found`）当致命错误中断脚本；且不支持 `&&` / `||`。
- `scripts/release.ps1` 已兼容双版本（内部显式 UTF-8 读写 + 原生命令 stderr 防护 + UTF-8 BOM）。新增/修改 `.ps1` 脚本时须遵守同样约定；本机已装 pwsh 7.6.4。

---

## 技术栈锁定

> 所有 AI 生成的代码必须严格遵守以下版本，不得引入未列出的主要依赖。

| 层级 | 技术 | 版本 |
|:---|:---|:---|
| 语言 | Dart | >=3.4 <4.0 |
| 框架 | Flutter | >=3.4 |
| 状态管理 | flutter_riverpod | 3.2.1（临时固定；规避 #4765；Notifier / AsyncNotifier；禁长期依赖 `legacy.dart`） |
| HTTP 客户端 | dio | ^5.4.0 |
| 路由 | go_router | ^17.0.0 |
| 本地结构化存储 | drift / drift_flutter | ^2.34.1 / ^0.3.1 |
| 图片磁盘缓存 | flutter_cache_manager / cached_network_image | ^3.4.1 / ^3.4.1 |
| 分享卡导出编码 | ironpress（方案 C：mozjpeg / oxipng / libwebp；默认 WebP，可选 JPEG/PNG）；Web 走 canvas / Skia PNG | git fork `Shirolin/ironpress@63a6e85`（临时，见「当前已知约束」；上游 pub ^0.2.0 的 iOS xcframework 不兼容 CocoaPods 1.16+） |
| 分享卡二维码 | qr_flutter（生成主题链接码；不读图、不扫码） | ^4.1.0 |
| 测试夹具位图 | image | ^4.2.0 |
| 网络状态 | connectivity_plus | ^6.1.4 |
| 设备机型标签 | device_info_plus（小尾巴细机型；失败回退平台名） | ^13.2.0 |
| 桌面窗口管理 | window_manager（自绘标题栏；仅 Windows / macOS / Linux） | ^0.5.1 |
| 系统托盘 | tray_manager（托盘图标 / 菜单；仅 Windows / macOS / Linux） | 0.8.3 |
| 桌面图标 / 快捷方式 | win32 + ffi（窗口图标 WM_SETICON；桌面 `.lnk` 创建与归属校验；仅 Windows） | ^6.3.0 / ^2.2.0 |
| 备份（L1 ZIP） | archive / file_selector / share_plus | ^4.0.9 / ^1.1.0 / ^13.2.0 |
| 回复插图 | file_selector + pasteboard；默认 Discuz 论坛附件（swfupload → `[attachimg]`）；备选 `p.sda1.dev` 外链 | 有 `[attachimg]` 时网页提交带 `attachnew`；否则 Mobile `sendreply`/`newthread` |
| 麻将脸表情 | `assets/emoticons/` + packs/list/ATTRIBUTION | 自 s1emoticon Release；无 LICENSE 已声明 |
| WebView | flutter_inappwebview（Android / iOS / macOS / Windows；Web / Linux 条件降级） | ^6.1.5（`flutter_inappwebview_android` 暂走 `dependency_overrides` git fork `Shirolin/flutter_inappwebview@51113eb` 修复 AGP 9 `proguard-android.txt`；上游 1.2.0 正式版发布后移除） |
| HTML 渲染 | flutter_html | ^3.0.0 |
| Cookie 管理 | dio_cookie_manager / cookie_jar | ^3.1.1 / ^4.0.8 |
| 安全存储 | flutter_secure_storage | ^10.x |
| 加密 | cryptography | ^2.x |
| 崩溃监控 | sentry_flutter（可选，通过 --dart-define 注入 DSN 启用） | ^9.0.0 |
| 包管理 | flutter pub | — |
| Lint | flutter_lints | ^6.0.0 |
| 运行环境 | Flutter SDK >=3.4 | 支持 Web / Android / iOS / Windows / macOS / Linux |

> Cookie 走 `PersistCookieJar` + 加密存储，不进 Drift、不进 `s1-backup`。不使用 Hive。

---

## Material Design 3 规范

> 所有 Flutter UI 代码必须遵守以下 M3 规则，违者视为 bug。

- **主题**：`useMaterial3: true` + `ColorScheme.fromSeed(seedColor: ...)`，禁手写色板
- **色彩**：UI 绘制一律从 `Theme.of(context).colorScheme` 取语义色
  - **允许**（见下方「M3 允许模式」）：`themeSeeds` 种子色、`Colors.transparent`、API 数据驱动色
  - **禁止**：`screens/` / `widgets/` 中 `Color(0xFF...)`、`Colors.red` 等语义替代
- **排版**：一律 `textTheme.*`；HTML 渲染须从 `textTheme` 桥接到 `flutter_html` 的 `FontSize`
  - **禁止**：裸写 `fontSize: 14` 等常量（头像 fallback 用 `FittedBox` + `textTheme`）
- **组件映射**：`NavigationBar` / `FilledButton` / `SegmentedButton` / 原生 `Badge`
  - 计数/楼层 → `Badge`；可点击标签/分页 → `Chip` / `ActionChip`
  - `SegmentedButton` 仅用于 2–5 个彼此相关、需要并列比较的选项，并保持至少 48dp 触控目标
  - **选中勾与前置 icon 二选一**：要么 `showSelectedIcon: false`（仅靠容器色表达选中态），要么保留勾且每段 `ButtonSegment` 必须提供语义 `icon`（选中时勾替换该 icon，避免文案左右跳动）。禁止「有勾、无前置 icon」
  - 紧凑屏上的五段短标签应设 `showSelectedIcon: false`，以容器色表达选中态；文案仍放不下时响应式改用下拉选择，禁止压缩字号或触控区域
- **层级**：M3 以色调高度（tonal）为主、阴影为辅。静止表面（`Card` / `AppBar` / Nav / SearchBar）必须显式 `elevation: 0`，靠 `S1Surface` 色阶分层；浮层（Menu / Dialog / Sheet / FAB）按 M3 使用低 elevation 或框架默认阴影
- **透明度**：一律用 `S1Alpha.*` token，禁止内联 `withValues(alpha: 0.x)`
- **排版常量**：`S1Typography.defaultBodySize` 为字号设置标准档，HTML 渲染通过 `S1Typography.bodySize(textTheme)` 桥接
- **Modal sheet 关闭**：标准高度抽屉 / `showS1AdaptiveSheet` **不放**顶栏关闭按钮；靠 drag handle（紧凑屏已由 API 提供）、点 scrim、系统返回 / Escape。禁止内容区再画一套自定义 drag handle。例外：`AlertDialog` 的取消/关闭 **actions**；全屏 modal 的顶栏关闭；内容错误/空态且无其它主操作时的内容区 CTA（如「关闭」）

**审计**：`dart scripts/audit_m3.dart --fail-on-error`（M3、系统底栏占位与导航栏图标亮度）与 `dart scripts/audit_cursors.dart --fail-on-error`（可点控件须走 `S1InkWell` 或显式 `mouseCursor`，见 [ADR 0010](docs/adr/0010-desktop-mouse-cursor-policy.md)）；CI / 本地均需通过

---

## 命名约定

- 文件命名：snake_case（如 `api_service.dart`、`thread_card.dart`）
- 函数/变量命名：camelCase（如 `fetchThreadList`、`isLoggedIn`）
- 类命名：PascalCase（如 `ApiService`、`ThreadCard`）
- 常量命名：camelCase（Dart 惯例，如 `maxRequestsPerSecond`）；全局常量类使用 PascalCase（如 `S1Constants`、`ApiConfig`）
- Provider 命名：camelCase + `Provider` 后缀（如 `authProvider`、`httpClientProvider`）
- Screen 命名：PascalCase + `Screen` 后缀（如 `HomeScreen`、`LoginScreen`）
- Widget 命名：PascalCase，按功能命名（如 `PostItem`、`QuoteBlock`）

---

## 架构边界

- **目录结构**：

```
lib/
├── config/       # 配置常量（API 地址、应用常量、环境变量）
│   ├── api_config.dart       # API 地址与模块名
│   ├── constants.dart        # 应用常量（UA、限速等）
│   ├── env_config.dart       # --dart-define 环境配置（日志、超时等）
│   └── resource_domains.dart # 资源域名规则（代理、认证、公开）
├── models/       # 纯数据模型（不含业务逻辑）
├── providers/    # Riverpod 状态管理（连接 services 与 UI）
├── screens/      # 页面级 Widget（路由目标）
├── services/     # 服务层（HTTP、API 调用、认证）
├── theme/        # Material 3 主题定义
├── utils/        # 工具函数（BBCode 解析等）
├── widgets/      # 可复用 UI 组件
│   ├── s1_error_view.dart    # 统一错误视图（维护/登录/通用）
│   └── ...
├── app.dart      # 应用入口与路由配置
└── main.dart     # 主入口（初始化 Drift / AppLocalData、HTTP 客户端）
```

- **模块职责**：
  - `config/`：只放静态配置，不含逻辑
  - `models/`：纯数据类，包含 `fromJson` 工厂方法，不依赖 Flutter
  - `services/`：封装所有外部交互（HTTP、Cookie、认证、本地 Drift、备份编解码），不依赖 UI 层
  - `providers/`：桥接 services 与 UI，管理状态生命周期，不含直接 HTTP 调用
  - `screens/`：页面组合层，调用 providers 获取数据，不直接调用 services
  - `widgets/`：可复用的 UI 片段，通过参数接收数据，不持有状态逻辑

- **标准数据流**：Screen / Widget → Provider / Notifier → Service → `S1HttpClient` / Dio → Discuz! API，单向，禁止跨层直调
  - Provider / Notifier 负责业务编排及 `loading/data/error`、缓存失效和关联刷新，不能退化为 Service 的无状态透传层
  - 纯 UI 状态（动画、展开收起、输入框、滚动）可留在 Widget；网络、持久化、认证、缓存和业务错误必须下沉
  - 保持最少必要分层，禁止为单一动作叠加无实际职责的 Controller / UseCase / Repository 包装

---

## 禁止模式

> 以下模式在本项目中绝对禁止，发现即指出，不得生成。

- 硬编码 secrets / API Key / 密码（必须走环境变量或配置文件）
- `eval()` 或类似的动态代码执行
- 裸 `catch` 吞掉异常（必须至少记录日志或向用户展示错误信息）
- 在循环内发起 HTTP 请求（N+1 问题）
- 外部 HTTP 请求不设 timeout
- 直接绕过 `S1HttpClient` 发起网络请求（必须走统一的限速与 Cookie 管理）
- 在 Widget 中直接调用 `ApiService`（必须通过 Provider）
- 在 Model 中引入 Flutter 依赖（models 层必须保持纯 Dart）
- 使用 `print()` 进行调试输出（lint 规则 `avoid_print` 已启用）
- 硬编码颜色值 `Color(0xFF...)` 或 `fontSize`（必须从 `colorScheme` / `textTheme` 获取）
- 使用 M2 废弃组件（`RaisedButton`、`BottomNavigationBar`、`ToggleButtons`、手写 `Badge`）
- 静止表面 `Card` / `AppBar` 使用非零 `elevation`（项目约定：列表卡与顶栏用色阶分层，不用投影；浮层阴影见「M3 允许模式」）

---

## 安全边界

- Secrets 管理方式：API 地址硬编码于 `ApiConfig`（公开论坛 API，无密钥）；用户凭据通过 API 登录表单提交，不在客户端持久化明文密码
- 认证方案：Cookie-based（Discuz! 原生 Cookie 认证） + formhash CSRF 防护
- 敏感数据范围：用户 Cookie（auth/session）通过 `PersistCookieJar` 加密存储；用户密码仅在登录请求中传输，不本地持久化
- CSRF 防护：`S1HttpClient` 自动从响应提取 formhash 并注入后续 POST 请求
- 速率限制：`S1HttpClient` 内置每秒最多 2 个请求的限速，保护 S1 服务器

---

## 环境变量配置（--dart-define）

> 所有可通过环境调整的参数统一在 `lib/config/env_config.dart` 中定义，通过 Flutter `--dart-define` 在编译期注入，零依赖。

```bash
# 默认（仅错误日志）
flutter run -d chrome

# 查看所有请求日志
flutter run -d chrome --dart-define=TALKER_LOG_LEVEL=all

# 正文渲染耗时打点（滑动卡顿排查）
flutter run -d chrome --dart-define=BBCODE_PROFILE=true

# 关闭 Talker
flutter run -d chrome --dart-define=TALKER_ENABLED=false

# 组合
flutter run -d chrome --dart-define=TALKER_LOG_LEVEL=all --dart-define=TALKER_MAX_HISTORY=1000
```

| Key | 类型 | 默认值 | 说明 |
|:---|:---|:---|:---|
| `TALKER_ENABLED` | bool | `true` | Talker 日志总开关 |
| `TALKER_LOG_LEVEL` | String | `error` | `error` 仅错误 / `all` 全部 |
| `TALKER_MAX_HISTORY` | int | `500` | Talker 历史记录上限 |
| `BBCODE_PROFILE` | bool | `false` | 正文 BBCode parse / Html build 耗时打点（滑动卡顿排查）；输出到控制台与 Talker（设置 → 关于 → 版本行点 5 下可见） |
| `PROXY_PORT` | int | `19080` | Web CORS 代理端口 |
| `PROXY_AUTH_TOKEN` | String | 空 | 非空时启用本地代理 token 校验（须与代理进程一致） |
| `CONNECT_TIMEOUT` | int | `20` | Dio 连接超时（秒） |
| `RECEIVE_TIMEOUT` | int | `30` | Dio 响应超时（秒） |
| `SEND_TIMEOUT` | int | `30` | Dio 发送超时（秒） |
| `IMAGE_UPLOAD_TIMEOUT` | int | `120` | 插图上传 send/receive 超时（秒；外链 `/ext-upload` 与论坛 `misc.php` swfupload 同上限） |
| `UPDATE_MANIFEST_URL` | String | jsDelivr CDN `docs/release/latest.json` | 应用升级清单主 URL（并发备用 GitHub raw） |
| `DISTRIBUTION` | String | `github` | 分发渠道：`github` / `play`（影响升级 CTA 链接） |
| `UPDATE_ALLOW_LOCAL_HOST` | bool | `false` | **仅 debug/profile 构建**：允许升级下载走本地 http 环回主机（`127.0.0.1`/`localhost`），用于本地端到端测试覆盖更新；release 恒不生效 |
| `SENTRY_DSN` | String | 空 | 非空时启用 Sentry；详见 `docs/sentry-setup.md` |
| `SENTRY_TRACES_SAMPLE_RATE` | String | `0` | 性能采样 0–1；默认仅错误 |
| `SENTRY_DEBUG_UPLOAD` | bool | `false` | debug 构建是否实际上传 |

新增配置项规则：
1. 在 `EnvConfig` 中添加 `static const` 字段，使用 `Xxx.fromEnvironment('KEY', defaultValue: ...)` 
2. 使用处引用 `EnvConfig.xxx`，禁止硬编码
3. 代理端口与 token 需与 `scripts/proxy_server.dart` 保持一致

---

## 完成标准（Definition of Done）

一个功能被认为"完成"，必须同时满足：

- 核心路径有自动化测试覆盖（`flutter test`）
- 异常路径（网络超时、API 错误、空数据）已处理并有用户友好提示
- 无 [CRITICAL] 级别审计问题
- 已原子提交，commit message 符合 Angular 规范（`<type>(<scope>): <subject>`）
- 通过 `flutter analyze` 无 error/warning（analysis_options.yaml 规则）
- 多平台兼容性已考虑（至少 Web + Android + Windows 验证关键路径）

---

## 发版与升级清单

> 完整流程见 [docs/release/README.md](docs/release/README.md)。下列为 AI **必须遵守**的硬规则，避免发版脚本与 `latest.json` 再次脱节。

- **发版走 `scripts/release.ps1`**：`build`（内置 `flutter clean` 保证二进制版本正确） → 上传 Release 附件 → **`manifest`**（写 `docs/release/latest.json` 直链）。禁止只手改 `latest.json` 而跳过 `manifest`。
- **发版前强制验证二进制**：AI 在发版前必须确认 `pubspec.yaml` 已先被更新，禁止基于未 `clean` 的旧产物直接上传 Release。
- **Android 应用内更新按 ABI 选包**：`UpdateCheckService.resolveAndroidApkUrl` 优先 `androidArm64V8aApk` / `androidArmeabiV7aApk` / `androidX8664Apk`；`androidApk`（universal）仅为回退。**禁止**把应用内更新「简化」为只下 universal，或让 `manifest` 只写 `androidApk`。
- **`manifest` 必须写入四个 APK 直链**（`release.ps1` 已内置校验，缺字段会抛错）。改发版逻辑时须同步 `docs/release/README.md` 与相关测试。
- **版本号格式与 `+build` 规则**：`pubspec.yaml` 格式为 `version: name+build`（如 `0.5.0+5`）。`name`（如 `0.5.0`）是面向用户的产品版本；`build`（如 `+5`）对应 Android `versionCode`。受 Android 降级安装机制（`INSTALL_FAILED_VERSION_DOWNGRADE`）限制，**`build` 必须在全项目中严格单调递增**，跨大/小版本时切勿重置为 `+1`。
- **版本比较只看 `pubspec` name**（如 `0.3.5`），忽略 `+build`；仅抬 build 不必改 `latest`。

---

## 当前已知约束

> 记录项目中已知的技术债或暂时妥协，避免 AI 重复提出或错误优化。

- flutter_html 已对齐稳定 `^3.0.0`；大版本升级时仍需回归帖子 HTML/BBCode 渲染
- Web 端受 CORS 限制，开发时需启动 `scripts/proxy_server.dart` 代理服务器
- 登录流程：全平台统一走 API 表单登录（`ApiService.login()`）；Web 端需配合 CORS 代理
- 本地结构化数据（settings / reading_history / poll_votes / blacklist 表）走 Drift；Cookie 走加密 `PersistCookieJar`。无 Hive。
- Native 图片使用 `flutter_cache_manager` 磁盘缓存；Web 主要依赖浏览器缓存。备份**禁止**包含图片缓存
- 跨客户端备份格式：`docs/backup-format-v1.md`（默认仅 L1 JSON ZIP；`native/` L2 可选且未作为默认导出）
- 黑名单：本地黑名单 MVP 已实现（Drift + 设置页管理 + 楼层加入；`scope`：`thread` 滤主题列表、`post` 折叠楼层、`pm` 预留）。不做服务端网页黑名单同步 / 屏蔽词表。
- 麻将脸：原 png/gif **已入库**；包定义 `packs.json`，清单 `download_list.txt`，声明 `ATTRIBUTION.md`。维护脚本从 [kawaiidora/s1emoticon](https://github.com/kawaiidora/s1emoticon) Release zip 导入（**无 LICENSE**，仅致谢再分发）；禁止 CI/扫论坛 CDN。读帖 **local-first**，单张缺失可回退论坛静态 CDN。
- test 目录覆盖率仍不足，尤其是 screens 和 widgets 层
- 技术栈现代化定案与拆分：`docs/plans/2026-07-12-tech-stack-modernization.md`（P0–P6 已落地后以本文件锁定表为准）
- flutter_riverpod 临时固定为 `3.2.1`：`3.3.2` 存在上游 [#4765](https://github.com/rrousselGit/riverpod/issues/4765) 的 Provider 订阅恢复期 `markNeedsBuild` 回归；升级前必须先通过路由 Provider 链回归测试。
- 分享卡导出（方案 C）：Native `ironpress`（mozjpeg / oxipng / libwebp 预编译）；默认 WebP，可选 JPEG / PNG。Web：`canvas.toBlob`（webp/jpeg）或引擎 Skia PNG。原定 `imagekit_ffi`（方案 B）因 `hooks` 与 `drift`/`sqlite3` 冲突未采用。
- ironpress 暂用 **git fork**（`Shirolin/ironpress@63a6e85`，pubspec 锁定 commit）：上游 0.2.0 的 iOS xcframework 中 sim slice 静态库名为 `libironpress-sim.a`，与 device slice 不一致，CocoaPods 1.16+ `validate_xcframeworks` 以「differing binary names」拒绝 `pod install`（iOS 首建 CI 暴露）。fork 已将 sim slice 重命名对齐；**上游合并修复后切回 pub 版本约束**（同步改 AGENTS 锁定表、README 技术栈表）。
- 启动器图标：黑/白 = solid-plate + **16%** 前景 inset；成品主题图（如 xb2，`androidMasterAsIcon`）= **同一 16% 前景 + 同图 full-bleed 背景**。禁止 mipmap-only、禁止成品图 0% 单层、禁止成品图再套纯色底板。细则：`docs/app-icons.md`；改完跑 `dart run scripts/sync_app_icons.dart`。
- 系统托盘（`tray_manager` 0.8.x）：经 `nativeapi` 以 build hook 打包 C++ 库，Android/iOS 也会带上 `libcnativeapi`（debug 约 2.3 MB/ABI），需本机/CI 有 NDK；Web 由 `lib/utils/desktop_tray.dart` 条件导入到 stub，禁止直接 `import 'package:tray_manager/...'`（其 `nativeapi_flutter` 依赖 `dart:io`，会破坏 Web 构建）。托盘右键菜单须显式 `setContextMenuTrigger(ContextMenuTrigger.rightClicked)`，原生 API 默认不自动弹出。托盘图标须从 `rootBundle` 读字节经 `Image.fromBase64` 传入，**禁用 `ImageAsset.fromAsset`**：后者把 `data/flutter_assets/...png` 的磁盘路径交给 GDI+，句柄会保留到图像销毁，导致 Windows 覆盖更新改名失败并整体回滚。

- Windows 单实例（`lib/utils/single_instance.dart`）：命名互斥量 `Local\S1er.SingleInstance`，第二实例用 `FindWindowW(null, 'S1er')` 激活已有窗口后退出。**覆盖更新拉起的进程必须跳过重复检查但仍持有互斥量**（`ensurePrimary(updateHandoff: true)`），否则旧进程还活着等 marker 时新进程会自己退出，更新必然失败。改名/改窗口标题时须同步 `_windowTitle` 与 `docs`。
  - **不要用 `GetLastError()` 判断 `CreateMutexW` 是否已存在**：Flutter release 中该值恒为 0（普通 Dart AOT 正常），曾导致第二实例照常启动。现改为 `OpenMutexW` 探测存在 → `CreateMutexW(bInitialOwner: 1)` → `WaitForSingleObject(0)` 校验所有权；互斥量句柄须保持打开至进程结束。
- 覆盖更新成功后会留下 `*.s1erold` 与 `.s1er-staging*`；旧进程退出前无法删除，由新进程启动时 `WindowsPortableUpdater.cleanupAfterUpdate()` 回收。`_performSwap` 失败时错误文案须带出被占用的文件名。
- Windows 桌面图标（`lib/services/desktop_icon_service*.dart`）：`s1er.exe` 的 PE 嵌入图标无法运行时修改；可选主题作用于**窗口/任务栏图标、自绘标题栏图标、托盘图标**与**本应用创建的桌面快捷方式**。`window_manager.setIcon` 仅接受 `.ico` 且会拼 `data/flutter_assets/` 前缀，故改为 `LoadImageW` + `WM_SETICON` 直接应用生成的 ICO；枚举窗口时须按**标题精确匹配** `S1er`（同进程 `GDI+ Window (s1er.exe)` 也非空，长度判断会误中）。托盘经 `DesktopTrayController.setIconAsset` 跟随主题，启动时由 `initialize(iconAsset:)` 一次性传入。桌面 `S1er.lnk` 只在归属本 exe 时覆盖/删除，同名他源快捷方式保持不动；任务栏已固定图标需取消固定后重新固定。Web/macOS/Linux 由 `desktop_icon_service_web.dart`（Web）/`isSupported=false`（其他桌面）短路。
- iOS 侧滑返回：`/forum/:fid` 与 `/thread/:tid` 使用 `NoTransitionPage`，绕开 `CupertinoPageTransitionsBuilder`，**iOS 边缘侧滑返回在这两个页面不生效**（帖子页另有 `S1SwipePagination` 三槽横滑翻页占用横向手势，恢复侧滑需先解决手势归属，独立评估后再改）。
- iOS 构建/性能排查：见 `docs/development.md` 的「iOS 构建与运行」；`flutter run` 默认 debug 包滚动卡顿属预期，体验与回帖排查一律用 `--release` / `--profile`。

### M3 允许模式

> 下列模式**合规**，不是 bug；审计脚本已排除或仅 WARN。

| 模式 | 位置 | 说明 |
|:---|:---|:---|
| `themeSeeds` 中 `Color(0xFF...)` | `lib/theme/app_theme.dart` | 仅作 `ColorScheme.fromSeed` 输入；色板预览（`theme_color_picker`）可直接渲染种子色 |
| `Colors.transparent` | SegmentedButton 未选中段、bbcode `.hide-content`、poll 未选中底 | 表示「无底色」，不是语义色替代 |
| Menu/PopupMenu `elevation: 3` | `lib/theme/app_theme.dart` | M3 浮层菜单规范；静止表面仍为 elevation 0 |
| 滚动导航浮层 `elevation: 3` | `lib/widgets/s1_fab_layout.dart` | `S1ScrollNavGroup` 叠在内容上，采用低于 FAB 的浮层阴影 |
| FAB 框架默认 elevation | `lib/theme/app_theme.dart` | 只覆写主色（`primary` / `onPrimary`），紧凑密度下为 40dp small FAB；不强制 elevation 0 |
| 装饰性 `BoxShadow` | `theme_color_picker.dart` 选中色块高亮 | 非 Card/AppBar elevation；阴影色用 `S1Alpha.cardOverlay` |
| API 投票色（对比度校验后） | `lib/utils/poll_bar_color.dart` | 优先 API `#RRGGBB`；对 `surfaceContainerHighest` 不足 3:1 时回退 `scheme.primary` |
| 交互/只读 `Chip` 与行内胶囊标签 | 筛选栏、`thread_card.dart`、`ActionChip` | 版块筛选栏与常规标签用 `Chip`；卡片行内紧凑标签（`_CategoryTag` / `_PageCountButton`）因 `RawChip` 存在 24dp 高度下限会撑高单行标题，允许使用 `Material + S1InkWell + StadiumBorder` 胶囊实现；纯计数/状态角标用 `Badge` |

### 系统底栏允许模式

> 传统三键导航 / 手势条区域须显式占位，避免内容或 FAB 落在系统栏上、或露出窗口黑边。`audit_m3.dart` 对 `lib/screens/` 强制执行下列规则（P0）。

**全屏独立路由**（无首页 `NavigationBar`）的合法 `Scaffold.body` 写法（三选一）：

1. **`S1PageBody`** — 纯列表 / 表单 / 空态（设置、阅读历史、登录等）
2. **`Column` + `PaginationBar`** — 始终渲染 `PaginationBar`（单页时组件内部走 `S1SystemBottomInset`）；禁止 `if (totalPages > 1)` 才显示（收藏页曾犯此错）
3. **审计白名单例外** — `compose_screen`（底栏 `SafeArea`）、`image_viewer_screen`（手写 `MediaQuery.paddingOf(context).bottom`）

**首页 Tab**（`home_screen` 子页面）禁止 `S1PageBody`，底部由 `S1HomeNavChrome` + `NavigationBar` 处理。`search_screen` / `messages_screen` 单页可无 `PaginationBar`。

**私信** `PaginationBar` 须 `reserveSystemBottomInset: false` + `applyBottomSafeArea: false`（底栏输入区自带 `SafeArea`）。

**图标亮度（P0）**：凡自绘底部 chrome 色的页面必须声明系统导航栏图标亮度，否则传统三键导航下出现「白底白图标」（手势导航只有一条细 handle，肉眼难以发现）。

- 全屏路由统一由 `MaterialApp.builder` 内的全局 `AnnotatedRegion<SystemUiOverlayStyle>`（`lib/widgets/s1_bottom_overlay_style.dart`）跟随 `ColorScheme.brightness` 下发。**不可依赖 AppBar 的自动注解**：Flutter 的 `_systemOverlayStyleForBrightness` 按设计剔除导航栏字段（backward-compat），引擎 `setSystemChromeSystemUIOverlayStyle` 的 `!= null` 守卫会因此从不调用 `setAppearanceLightNavigationBars`。
- **仅在 `MediaQuery.paddingOf(context).bottom > 0` 时下发样式**。该条件等价于「内容画到了系统导航栏之后」（Android 15+ 强制 edge-to-edge），此时导航栏区由自绘色带承担。`bottom == 0` 时（如 Android 10-14）导航栏由系统以不透明底绘制、底色随系统深色模式与 OEM 主题变化，字段须保持 `null` 以维持系统默认，否则会出现「图标随应用主题、底色随系统主题」的错配。
- **禁止**只改 `android/app/src/main/res/values*/styles.xml`：XML 主题无法跟随应用内 `themeMode`（用户可强选），且 API 36 起部分属性已被系统忽略。
- 不设 `systemNavigationBarColor`：API 35+ 引擎会忽略它（仅在 `SDK_INT < API_35` 时调用 `setNavigationBarColor`），旧版本保持 `null` 才能精确保留系统不透明默认色；自绘色带已负责底色，故在 `ownsNavBar` 时设 `systemNavigationBarContrastEnforced: false` 关闭系统 80% scrim（否则会叠加成更亮的白底）。
- 审计规则：`missing-bottom-overlay-style`（全局声明缺失）。依赖 `_bottomChromeMarkers` 字面匹配，**新增底部 chrome 组件时须同步扩充该列表**。

### M3 技术债

> 当前无未偿还项。Widget 测试须使用 `AppTheme` 或 `test/helpers/test_theme.dart` 的 `wrapWithAppTheme`。

---

## Cursor Cloud specific instructions

> 面向后续 Cloud Agent 的持久化环境说明（依赖已由 update script `flutter pub get` 自动刷新，此处只记录非显而易见的启动/运行注意事项）。

- **Flutter SDK**：预装在 `/home/ubuntu/flutter`（stable，Dart 3.12+），已通过 `~/.bashrc` 加入交互式 shell 的 PATH。非交互式脚本请用全路径 `/home/ubuntu/flutter/bin/flutter`。
- **Lint / Test**：`flutter analyze`（当前 0 issue）与 `flutter test`（250+ 测试）。注意：**首次** `flutter test` 会一次性编译引擎测试产物，可能数分钟无输出（输出被 shell 缓冲），属正常；产物缓存后整套测试约数秒到十几秒。用 `--reporter expanded` 可看到实时进度。
- **Pre-commit**：安装 `.\scripts\install_precommit.ps1` 后，默认 `S1_PRECOMMIT=full`（format + analyze + test + M3 + cursor）。小改用 `S1_PRECOMMIT=lite`；完全跳过用 `skip` 或 `git commit --no-verify`（**仅当用户明确要求跳过时**）。源脚本：`scripts/pre-commit-hook.sh`；用法见 [CONTRIBUTING.md](CONTRIBUTING.md)。
- **M3 审计**：`dart scripts/audit_m3.dart --fail-on-error` 扫描 `lib/`（P0/P1）、`lib/screens/` 系统底栏合规与 `test/`，报告输出至 `reports/m3_audit_<date>.md`。
- **指针策略审计**：`dart scripts/audit_cursors.dart --fail-on-error` 扫描 `lib/`，可交互的裸 `InkWell` 且无显式 `mouseCursor` 即失败；规则与理由见 [ADR 0010](docs/adr/0010-desktop-mouse-cursor-policy.md)。
- **运行 Web 开发环境（推荐的可测试目标）**：需要同时启动两个进程（标准命令见 [docs/development.md](docs/development.md)）：
  1. CORS 代理：`dart run scripts/proxy_server.dart`，监听 `http://localhost:19080`，转发到 `https://stage1st.com/2b/...` 并处理 CORS/Cookie。
  2. Flutter Web：`flutter run -d web-server --web-port 8080 --web-hostname 0.0.0.0`（无头 VM 用 `web-server` 设备，避免依赖 Chrome 调试扩展；桌面 Chrome 可直接访问 `http://localhost:8080`）。
  Web 端 API 请求由 `S1HttpClient` 在 `kIsWeb` 时重写到代理端口，**代理必须先启动**，否则论坛数据加载失败。
- **登录门控**：论坛浏览相关 Tab 需登录；未登录显示登录引导。Web 端登录走 API 表单；游客 API 仍可用于服务层/代理验证。完整登录管线已验证：无效凭据返回 `mobile:login_invalid`。
- **网络**：`stage1st.com` 在本环境可直连（游客 API 可读取版块数据）。
- **⚠️ 登录与写操作务必克制**：若本地配置了 `S1_TEST_USERNAME` / `S1_TEST_PASSWORD` 等凭据（切勿写入仓库），**严禁频繁登录、暴力重试或高频请求**，否则可能触发论坛风控。原则：
  - 优先用**游客 API**（`module=forumindex` / `forumdisplay` / `viewthread` 无需登录即可读取）做验证，尽量不登录。
  - 确需登录时，一次成功即可；`scripts/proxy_server.dart` 会在内存中保存已登录的 S1 Cookie 并自动附加到后续所有上游请求，因此**登录一次后无需重复登录**，浏览器端刷新页面即可通过 `checkSession()` 复用会话。
  - 切勿写循环/压测脚本调用登录接口；`S1HttpClient` 自带每秒 2 请求限速，不要绕过。
  - 凭据只放本机环境变量或私密 CI secrets，永不提交。

---

## Agent skills

### Issue tracker

Issues live as GitHub issues in `Shirolin/s1er`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context: `GLOSSARY.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.
