# ET Mirror（ETOS）· 局域网实时投屏

> 同一局域网内，把「服务端」的屏幕低延迟实时投到「客户端」。纯局域网直连，不经过任何公网服务器；Dart + Flutter 一套代码，覆盖 Android / Windows / Linux / macOS。

- 当前版本：**1.1.2**（ETOS）
- 官方仓库：<https://github.com/ETQWFD/ET-Mirror>
- 发布页：<https://github.com/ETQWFD/ET-Mirror/releases>
- 品牌与版权：**ETOS** · 版权所有 © 2027 ETOS 保留所有权利
- 许可协议：[`LICENSE`](LICENSE)（ET Mirror 软件许可协议与免责声明）

> **免责声明摘要**：本软件按“现状”（AS IS）提供，不附带任何明示或默示担保；在任何情况下，ETOS 官方及开发者均不对任何直接、间接、附带、特殊、惩罚性或后果性损害承担任何责任。完整条款见 [`LICENSE`](LICENSE)，应用内「设置 → 许可协议与免责声明」也可查看。

---

## 1. 架构与协议

```
服务端（画面源）                                   客户端（观看端）
├─ UDP 45678   DiscoveryResponder                  ├─ UDP 45678  DiscoveryScanner（启动爆发探测 + 每秒广播）
├─ TCP 45679   WebSocket 信令服务（JSON 文本帧）     ├─ WebSocket 45679 客户端
├─ flutter_webrtc：getDisplayMedia → Offer 发起方   ├─ flutter_webrtc：answer + 渲染 RTCVideoView
└─ UI：二维码 / 4 位配对码 / 配对确认 / 观看端列表    └─ UI：附近设备列表 / 配对码输入 / 播放器 / 设置
```

### 1.1 UDP 局域网发现（端口 45678）

- 客户端启动后立即按 0/150/400/800ms 多轮爆发探测，之后每秒向 `255.255.255.255:45678`、各网卡 `/24` 定向广播地址及 `127.0.0.1` 发送 `ET_DISCOVER`；广播目标每 15 秒才刷新一次，不每秒枚举网卡
- 服务端收到后**只单播回复给请求方**，内容不含配对码与配对状态：

```json
{"t":"ET_ANNOUNCE","id":"<uuid>","name":"<房间名>","wsPort":45679}
```

- 客户端收到后按 `ip:port` 去重并刷新列表；超过约 5 秒没再收到同一设备则从列表移除

### 1.2 WebSocket 信令（端口 45679，JSON 文本帧）

| 方向 | 消息 | 说明 |
| --- | --- | --- |
| C → S | `{"op":"pair","code":"1234","device":"设备名"}` | 配对请求（`device` 用于服务端确认框展示来源设备） |
| S → C | `{"op":"pair_denied","reason":"code_mismatch"\|"user_denied"\|"capture_failed"}` | 拒绝配对 |
| S → C | `{"op":"pair_ok"}` | 服务端用户点「确认」后放行 |
| S → C | `{"op":"offer","sdp":"v=0..."}` | 服务端是媒体源，由服务端 `createOffer` |
| C → S | `{"op":"answer","sdp":"v=0..."}` | 客户端回 `answer` |
| 双向 | `{"op":"ice","candidate":"candidate:...","sdpMid":"0","sdpMLineIndex":0}` | Trickle ICE |

- 配对码是服务端每次启动/刷新随机生成的 4 位数字；配对码不对直接 `pair_denied(code_mismatch)`，不打扰服务端用户；配对码正确时服务端弹确认框（来源设备 / 配对码 / 来源地址），用户点「确认」才回 `pair_ok`。
- 未知 `op` 一律忽略。

### 1.3 二维码

```
etmirror://pair?id=<服务端uuid>&ip=<服务端IP>&port=45679&code=<4位数字>
```

- 服务端用 `qr_flutter` 渲染二维码（白底黑码保证识别率）
- 客户端 Android 使用系统 CameraX 预览 + 纯 Dart `zxing2` 解码 Y 平面中心区域（不引入 ML Kit / GMS，安装包更小、启动更快），扫到后自动填入 ip/port/code 并直接发起配对；桌面端没有摄像头时扫码按钮退化为「手动配对」弹窗（输入地址/端口/配对码）

### 1.4 WebRTC

- `flutter_webrtc`，`iceServers` 为空数组，只用 host candidate 局域网直连（无 STUN/TURN 公网探测）
- 视频约束：`{video: {mandatory: {frameRate: 30}}, audio: false}`（只投屏，不收发音）
- 入口 `main()` 在创建任何 PeerConnection 前启用 `zeroPlayoutDelay`（解码即播，不等抖动缓冲）与 `enableWARP`（DTLS 搭 ICE 绑定，建连约 6 RTT→2 RTT，开启 DSCP）
- 发送端编码参数：30fps 上限、2Mbps 上限、128kbps 下限、`maintain-framerate`，并在 offer 发出后异步 `setParameters`，不阻塞首轮协商；answer 先发再后台补加先到 ICE；渲染器与 PeerConnection 并行初始化
- 客户端 `getStats()` 每秒轮询一次，显示 `宽×高 · fps · RTT ms`；仅在数值变化时刷新状态，投屏期间暂停局域网扫描

---

## 2. 功能清单（1.1.2）

### 2.1 服务端（画面源）

- 首页左侧：扫码配对卡片（二维码 + 4 位大号配对码 + 「刷新配对码」按钮），窄屏自适应尺寸；左上角为 **ETOS** 品牌徽标与**服务端角色图标**（白色手机 + 发送信号波）
- 首页右侧：房间名（默认 `ETOS Mirror`）、本机地址 `ip:wsPort`、状态（等待开始监控 / 正在启动实时监控 / 实时监控中）、当前连接数、观看端设备列表、「停止监控」按钮；**启动约 350ms 后自动进入实时监控**，即使没有客户端也持续采样屏幕，新客户端接入可直接复用画面流；所有观看端断开后继续监控，只有用户手动「停止监控」才结束
- 收到配对请求：弹出「配对请求」确认框（来源设备 / 配对码 / 来源地址；拒绝 / 确认）
- 实时监控中：每条配对成功的连接建立一条 PeerConnection 推流（30fps 上限、2Mbps 上限、128kbps 下限、MAINTAIN_FRAMERATE 降级策略、包含鼠标指针）；主界面、窗口标题、托盘提示与 Android 常驻通知均显示「实时监控中」/「已开始实时监控 · 正在同步投屏」
- 设置页：
  - 修改房间名（持久化）
  - 设备信息（房间 ID / 本机地址 / UDP 发现端口 / 版本 v1.1.2）
  - **版本与更新**：显示当前版本、更新来源、更新对象（仅更新服务端，不会更新成客户端），提供「检查更新」按钮
  - **许可协议与免责声明**：中文协议全文页 + 打开 GitHub 仓库
  - 关于：ET Mirror 服务端 · 版本 1.1.2 · ETOS 出品 · 版权所有 © 2027 ETOS
- 桌面端外壳：`window_manager` + `tray_manager`：默认窗口 1040×720（最小 780×560），窗口标题 `ETOS · ET Mirror 服务端`；托盘菜单「显示主界面 / 退出」；关闭按钮与托盘退出均走二次确认（最小化到托盘 / 取消 / 退出）
- Android 专属（server flavor）：
  - 启动后先弹出系统录屏授权（`Helper.requestCapturePermission(fullScreenOnly:true)` 保存 MediaProjection token），授权成功后启动前台服务 `ScreenShareService`（`foregroundServiceType=mediaProjection`，常驻通知标题「ETOS Mirror 服务端」、正文「实时监控中 · 正在同步投屏」），再调 `getDisplayMedia` 复用该 token 开始捕获
  - 通知栏「停止监控」/「关闭」→ `CloseConfirmActivity` 二次确认 → 确认后回调 Dart 停止监控
  - 设置页「后台保活」：忽略电池优化白名单（检查/申请）、厂商自启动设置跳转
  - 权限：`INTERNET`、`ACCESS_NETWORK_STATE`、`ACCESS_WIFI_STATE`、`CHANGE_WIFI_MULTICAST_STATE`、`RECORD_AUDIO`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_MEDIA_PROJECTION`、`POST_NOTIFICATIONS`、`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`；并显式移除 camera 插件可能合并进来的 `CAMERA`

### 2.2 客户端（观看端）

- 附近设备列表：启动即自动扫描，同时后台预热渲染器；显示房间名 + `ip:port`；首个结果自动聚焦（方向键选择、OK 键连接、返回键退出）；顶部提供「刷新」「扫码配对」「设置」，手机窄屏自动折成两行不再裁切「设置」
- 客户端角色图标：白色显示器 + 接收箭头 + 信号波（Android 启动图标、桌面窗口/托盘图标、应用内徽标统一使用）
- 点击房间 → 输入 4 位配对码（自动聚焦、大号等宽数字）→ 点「连接」或回车提交
- 连接过程全屏状态页：正在连接服务端 / 等待服务端确认 / 正在建立画面通道（可取消）；WebSocket 连接失败 350ms 后自动重试一次，单次连接超时 6 秒、整体 8 秒，并在超时页给出 `ip:port` 与「在服务端 Windows 防火墙放行 TCP 45679」的排障提示
- 播放页：`RTCVideoView` 全屏黑底等比居中渲染；顶部渐变信息条（ETOS 徽标、房间名、分辨率 · 帧率 · 延迟、断开按钮），窄屏自动折成两行避免溢出
- 失败页：按原因给出中文提示，提供「扫码配对」「返回列表」
- **设置页（1.1.2 新增）**：关于（版本 1.1.2、ETOS 版权）、版本与更新（**只检查并更新客户端**）、许可协议与免责声明、打开 GitHub 仓库
- Android 专属（client flavor）：`CAMERA` 权限，CameraX 预览 + 纯 Dart zxing2 扫码（已移除 mobile_scanner / ML Kit）；显式移除 `RECORD_AUDIO` 与 `POST_NOTIFICATIONS`

### 2.3 检查更新（服务端 / 客户端各自独立）

- 更新清单：仓库根目录 [`update.json`](update.json)，按 `latest.server` / `latest.client` 分别给出最新版本号、更新说明、发布页与各平台下载地址
- 兜底：`update.json` 不可达时，读取 GitHub Releases API，只匹配本角色标签 `server-v*` / `client-v*`
- 版本比较采用语义化版本；**服务端只读 `server` 字段，客户端只读 `client` 字段**，不会出现“客户端更新成服务端”的问题
- 交互：
  - 启动约 4 秒（客户端 10 秒，避开首次配对高峰）后自动静默检查；有新版本时弹窗（当前版本 / 最新版本 / 更新对象 / 更新说明）
  - 「**暂不更新**」：关闭弹窗并记住该版本，之后自动检查不再打扰；保持当前版本
  - 「**立即更新**」：打开系统浏览器，跳转到本软件 GitHub 仓库中**本角色 + 当前平台**对应的下载地址（Android 按 ABI 选 APK，Windows 选 Setup.exe，Linux 选 tar.gz）；若无精确平台地址则退回该角色的 Release 页面
  - 设置页「检查更新」手动检查：无更新提示「已是最新版本」，网络失败给出中文提示
- 平台识别：`dart:ffi Abi.current()` 区分 Android arm64 / armv7 / x86_64，`Platform` 区分 Windows / Linux / macOS

### 2.4 品牌、版权与许可协议（1.1.2）

- 角色图标：服务端 = 手机发送信号，客户端 = 屏幕接收信号，Android mipmap、Windows `.ico`、Linux 桌面/托盘、应用内徽标统一

- 界面左上角徽标：`ETOS`（服务端首页、设置页、许可协议页、客户端列表/连接/播放/扫码/设置页均展示）
- 窗口标题、Android 桌面应用名：`ETOS Mirror 服务端` / `ETOS Mirror 客户端`
- 版权声明（中文）：`版权所有 © 2027 ETOS 保留所有权利`
- 许可协议：中文《ET Mirror 软件许可协议与免责声明》，涵盖许可范围、使用须知、免责声明（官方对任何直接/间接/附带/惩罚性/后果性损害不承担责任；投屏内容引发的版权、隐私等纠纷由用户自行承担；赔偿责任上限为 0 元）、第三方开源组件、适用法律等；仓库根目录 `LICENSE`，应用内可查看全文

### 2.5 APK 加固（1.1.2）

- Dart AOT 符号混淆：`flutter build apk --obfuscate --split-debug-info=build/symbols/<role>`
- R8 代码混淆 / 压缩 + 资源压缩：`isMinifyEnabled = true`、`isShrinkResources = true`，规则见 `android/app/proguard-rules.pro`（保留 Flutter、flutter_webrtc、Kotlin 协程相关类；已移除 mobile_scanner / MLKit 规则，CameraX 规则由 AAR 自带）
- release 签名（V2/V3）沿用 `android/key.properties` + `android/keystore/etmirror-release.jks`

### 2.6 桌面端通用

- 深色主题（底 `#0D1117`、主色 `#1F6FEB`），`material_symbols_icons` 图标
- 机器 `hostname` 过长时设备名展示截断到 32 字符加省略号

---

## 3. 源码结构

```
et_mirror/
├─ lib/
│  ├─ main_server.dart / main_client.dart     # 两个入口（ProviderScope + MaterialApp）
│  ├─ app/
│  │  ├─ theme.dart                           # 主题、组件、ETOS 徽标（ByEtBadge）
│  │  ├─ license_page.dart                    # 许可协议全文页 + kLicenseText
  │  ├─ role_icon.dart                       # 服务端/客户端角色图标
│  │  └─ update_ui.dart                       # 检查更新弹窗（暂不更新 / 立即更新）
│  ├─ core/
│  │  ├─ app_info.dart                        # 版本/品牌/版权/仓库与清单地址
│  │  ├─ update_service.dart                  # 更新检查、角色隔离、平台选择、打开浏览器
│  │  ├─ protocol.dart / discovery.dart / signaling.dart / local_info.dart
│  ├─ server/                                 # 服务端核心、控制器、UI、设置页、Windows 防火墙、Android 原生桥
│  ├─ client/                                 # 客户端核心、控制器、UI、设置页、扫码页
│  └─ desktop/desktop_shell.dart              # 窗口、托盘、关闭二次确认
├─ android/                                   # Gradle（flavor server/client）、加固规则
├─ linux/ windows/ macos/                     # 桌面 runner
├─ packaging/                                 # linux / windows(etmirror.iss + ps1) / macos 打包脚本
├─ .github/workflows/build-windows.yml        # GitHub Actions：Windows 原生构建并发布 Release
├─ update.json                                # 检查更新清单（各角色独立）
├─ LICENSE                                    # 中文许可协议与免责声明
├─ assets/ screenshots/ tool/ test/
```

---

## 4. 发布产物与安装（1.1.2）

### 4.1 GitHub Releases（推荐下载渠道）

| 角色 | 标签 | 包含产物 |
| --- | --- | --- |
| 服务端 | `server-v1.1.2` | 3 个 Android APK、Windows 安装包 + 便携包、Linux deb + tar.gz |
| 客户端 | `client-v1.1.2` | 3 个 Android APK、Windows 安装包 + 便携包、Linux deb + tar.gz |

- 发布页：<https://github.com/ETQWFD/ET-Mirror/releases>
- 每个 Release **只包含一个角色的产物**，与软件内“检查更新”的跳转规则一致
- 所有产物同时提供 `SHA256SUMS.txt` 校验清单

### 4.2 Windows（x64 EXE 原生构建）

- `ET-Mirror-Server-Setup-1.1.2-x64.exe` / `ET-Mirror-Client-Setup-1.1.2-x64.exe`：Inno Setup 安装包（安装到 `%LOCALAPPDATA%\Programs\ETOS Mirror\...`，创建开始菜单与桌面快捷方式，中文安装向导）
- `ET-Mirror-Server-1.1.2-windows-x64-portable.zip` / `ET-Mirror-Client-1.1.2-windows-x64-portable.zip`：免安装便携包，解压后运行 `ETMirrorServer.exe` / `ETMirrorClient.exe`
- 构建方式：GitHub Actions `windows-latest` 运行器原生 `flutter build windows --release`（云主机不接触用户本地系统，也不依赖本地 Windows 环境），工作流见 `.github/workflows/build-windows.yml`

### 4.3 Linux（x86_64）

| 角色 | deb | 免安装 tar.gz |
| --- | --- | --- |
| 服务端 | `et-mirror-server_1.1.2_amd64.deb` | `et-mirror-server-1.1.2-linux-x64.tar.gz` |
| 客户端 | `et-mirror-client_1.1.2_amd64.deb` | `et-mirror-client-1.1.2-linux-x64.tar.gz` |

```bash
sudo apt install ./et-mirror-server_1.1.2_amd64.deb
sudo apt install ./et-mirror-client_1.1.2_amd64.deb
```

- deb 安装到 `/opt/et-mirror/{server,client}/`，注册桌面菜单项（`ETOS Mirror 服务端/客户端`）与 hicolor 图标，创建 `/usr/bin/et-mirror-{server,client}` 符号链接
- 依赖：GTK3、libayatana-appindicator3、libepoxy、libgbm、libegl、X11/XCB 相关库；推荐安装 PulseAudio 或 PipeWire（WebRTC 初始化需要）

### 4.4 Android（按 ABI 拆分，release 加固签名包）

| 角色 | 文件 |
| --- | --- |
| 服务端 | `ET-Mirror-Server-1.1.2-{arm64-v8a,armeabi-v7a,x86_64}.apk` |
| 客户端 | `ET-Mirror-Client-1.1.2-{arm64-v8a,armeabi-v7a,x86_64}.apk` |

- 推荐 `arm64-v8a`（64 位真机）；`armeabi-v7a` 给 32 位老机；`x86_64` 给模拟器；同一角色三选一
- 两个 flavor 的 `applicationId` 不同（`com.et.etmirror.server` / `com.et.etmirror.client`），可同时安装
- 版本：versionName `1.1.2`、versionCode `2004`
- 签名：工程内 `android/keystore/etmirror-release.jks`（`android/key.properties`，仅作演示/自用发布签名，正式上架请替换为自己的 keystore；该密钥不提交到公开仓库）

---

## 5. 构建命令

环境：Flutter 3.47.7（Dart 3.13.x）、JDK 17、Android SDK（platforms 34/35/36、build-tools 36.0.0、NDK 28.2.13676358）。

### 5.1 Android（加固 + 混淆）

```bash
export ANDROID_HOME=/home/user/dev/android-sdk
export JAVA_HOME=/home/user/dev/jdk-17
flutter build apk --release --split-per-abi --flavor server -t lib/main_server.dart \
  --obfuscate --split-debug-info=build/symbols/server
flutter build apk --release --split-per-abi --flavor client -t lib/main_client.dart \
  --obfuscate --split-debug-info=build/symbols/client
```

> 符号表保存在 `build/symbols/<role>/`（不入库），用于还原崩溃堆栈。

### 5.2 Linux

```bash
bash packaging/linux/build_linux.sh all    # 产出 dist/linux/ 下 4 个包
```

### 5.3 Windows

- 方式一（自动化，推荐）：GitHub 仓库 Actions → `Build Windows packages` → Run workflow，输入版本号 `1.1.2`；工作流在 `windows-latest` 上编译、打包并上传到 `server-v1.1.2` / `client-v1.1.2` Release
- 方式二（本机 Windows 10/11 x64，安装 Flutter 3.47.7 + VS 2022 C++ 桌面开发 + Inno Setup 6）：

```powershell
powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role server -Version 1.1.2
powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role client -Version 1.1.2
```

### 5.4 macOS

```bash
bash packaging/macos/build_dmg.sh server 1.1.2
bash packaging/macos/build_dmg.sh client 1.1.2
```

### 5.5 测试与检查

```bash
flutter analyze
flutter test            # 17 个用例：更新服务、虚拟网卡过滤、360×800/320×640 窄屏布局、扫码 Y 平面解码
```

---

## 6. 已知限制与注意事项

1. **macOS 首次录屏**：需到「系统设置 → 隐私与安全性 → 屏幕录制」授权后重启应用，否则捕获失败（应用内会有提示）。
2. **Windows 防火墙**：服务端启动 1.2 秒后自动检查 `ETOS-Mirror-Server-TCP-45679` / `ETOS-Mirror-Server-UDP-45678` 入站规则；缺失时（首次启动）自动请求一次 UAC 提权添加，失败则首页显示警告卡与「一键放行端口」按钮。安装版在安装阶段即以管理员权限写入规则，卸载时移除。
3. **Windows 真机验证边界**：Windows 安装包由 GitHub 官方 Windows 运行器原生构建并做“进程启动存活”冒烟测试；本云主机为 Linux，无法代替 Windows 真机验证界面与投屏，如遇问题请反馈。
4. **Android 真机**：APK 已通过 aapt2/apksigner 校验包名、权限、签名与加固配置，未在实体手机上点测；模拟器/真机测试时请允许录屏、通知与相机（客户端）权限。
5. **APK 签名**：内置演示签名密钥不随公开仓库分发；自行从源码构建如需一致签名请恢复自己的 keystore。
6. **检查更新依赖网络**：应用需能访问 `raw.githubusercontent.com` / `github.com`；网络不可达时手动检查会给出中文提示，不影响局域投屏功能。
7. **更新清单维护**：发布新版本时需同步更新仓库根目录 `update.json` 中对应角色的 `version` 与 `downloads` 地址。

---

## 7. 验证记录（云主机，2027-01-01）

- `flutter analyze`：No issues found
- `flutter test`：17 个用例全部通过（更新服务 5 项、虚拟网卡识别 2 项、360×800 与 320×640 窄屏布局 8 项、zxing2 Y 平面解码 2 项）
- Linux 端 1.1.2（Xvfb 双显示，服务端 :77 / 客户端 :78）：
  - 服务端启动后自动进入「实时监控中」，窗口标题为 `ETOS · ET Mirror 服务端 · 实时监控中`，无客户端时也保持捕获
  - 客户端启动后立即发现 `127.0.0.1:45679`；输入配对码 → 服务端确认 → 点击确认后 **0.092 秒**客户端进入「实时投屏中」并渲染画面（`480×300 · 25–27 fps · 0–1 ms`，另一轮 `1280×800 · 27 fps · 0 ms`）
  - 在服务端点击「刷新配对码」（8583→8335），客户端画面同步更新，前后帧差异 49,577 像素，确认实时投屏不是静态帧
  - 客户端断开后服务端保持「实时监控中」；客户端自动恢复附近设备扫描并立即重新发现服务端
  - 最终重建产物（含独立 `qr_decoder.dart`）复测：点击确认到「实时投屏中」**0.146 秒**，渲染 `320×200 · 26 fps · 0 ms`，画面为服务端真实窗口
- Windows 端：GitHub Actions `windows-latest` 运行 `53105575759` 成功（6m10s），服务端/客户端 EXE 冒烟测试均 `ALIVE`（pid 7816 / 6804），两个 Release 各含 7 个资产（详见 Release 说明）
- Android 端：3 ABI × 2 角色 release 加固 APK 构建通过；aapt2/apksigner 校验 versionName `1.1.2`、versionCode `4004/3004/6004`、包名/权限/签名；服务端无 `CAMERA` 权限、客户端有 `CAMERA`；APK 内已无 `libbarhopper_v3.so`、ML Kit 模型与 ML Kit 类
  - 体积对比 1.1.1 → 1.1.2：服务端 arm64 `37,930,923 → 31,608,771` 字节（-16.7%）、v7 `27,918,883 → 23,251,509`（-16.7%）、x64 `44,222,371 → 36,999,102`（-16.3%）；客户端 arm64 `37,996,447 → 31,936,435` 字节（-15.9%）、v7 `27,968,019 → 23,644,709`（-15.5%）、x64 `44,353,431 → 37,326,766`（-15.8%）
- 更新检查：`update.json` 中 2 角色 × 7 平台共 14 个下载链接全部 HTTP 200

---

## 8. 版本历史

### v1.1.2（2027-01-01）
- 性能：启用 WebRTC `zeroPlayoutDelay`（解码即播）与 `enableWARP`（建连约 6 RTT→2 RTT、DSCP），服务端/客户端首帧与连接更快
- 性能：服务端发送码率调整为 2Mbps 上限 / 128kbps 下限并保留 `maintain-framerate`；发送端参数改为 offer 发出后异步应用，不再阻塞首轮协商；answer 到达后 ICE 补加转后台
- 性能：客户端 pair 请求不再等待渲染器初始化；渲染器与 PeerConnection 并行创建；合并并发 PeerConnection 创建；answer 先发再后台补加 ICE；投屏期间暂停局域网每秒扫描、断开/失败自动恢复；统计值不变不刷新界面
- 性能：局域网发现启动即多轮爆发探测（0/150/400/800ms），网卡枚举缓存 15 秒；客户端自动检查更新延后至 10 秒
- 瘦身：移除 `mobile_scanner` / ML Kit 条码原生库与模型，Android 客户端扫码改为系统 CameraX 预览 + 纯 Dart `zxing2`（不依赖 GMS），APK 体积减少约 16%
- 变更：版本号 1.1.2（Android versionCode 2004）；README、许可协议、更新清单与发布说明同步

### v1.1.1（2027-01-01）
- 修复：手机客户端点击附近设备后「连接超时」——服务端改为先绑定 WebSocket 45679 再启动 UDP 发现；客户端后台预热渲染器、连接失败自动重试一次、超时 6 秒并给出 ip:port 与防火墙排障提示；虚拟网卡/VPN 地址不再优先写入二维码；新增 Windows 防火墙规则自动检查与一键放行（安装版安装时写入规则）
- 修复：服务端画面不实时/启动慢——启动即自动进入实时监控并持续捕获（无客户端也保持、所有客户端断开不停止），优化编码参数与降级策略以保帧率
- 修复：服务端启动后仅后台运行——主窗口、任务栏、托盘提示、Android 常驻通知与系统任务均显示「实时监控中 / 已开始实时监控 · 正在同步投屏」，关闭窗口可最小化到托盘继续监控
- 修复：手机窄屏界面错乱——客户端顶栏「刷新/扫码配对/设置」自动折行不裁切、播放页顶栏两行、服务端头部/状态/连接数/二维码自适应、底部按键提示省略号保护
- 新增：服务端（手机发送信号）与客户端（屏幕接收信号）专属角色图标，覆盖 Android/Windows/Linux/托盘/应用内
- 变更：版本号 1.1.1（Android versionCode 2003）；许可协议新增第 6 条：官方不对特定网络、防火墙、设备环境下的连通性、兼容性、实时性作保证，也不对因此造成的无法连接、延迟、中断或启动失败承担责任

### v1.1.0（2027-01-01）
- 新增：服务端 / 客户端“检查更新”（角色隔离、暂不更新记忆、立即更新跳转 GitHub 仓库对应角色与平台下载）
- 新增：中文《ET Mirror 软件许可协议与免责声明》（应用内页面 + LICENSE）
- 新增：Windows x64 原生构建 EXE 安装包与便携包（GitHub Actions）
- 变更：品牌/关于页/窗口标题/应用名升级为 ETOS，版权声明中文化
- 变更：APK 加固（R8 + 资源压缩 + Dart 符号混淆）
- 修复：版本号显示、应用名与资源覆盖等已知问题

### v1.0.0（2027-01-01）
- 首个版本：UDP 发现、WebSocket 配对、WebRTC 投屏、Android/Linux 构建

---

## 9. 许可协议与免责声明

完整条款见 [`LICENSE`](LICENSE)。再次提示：

- 本软件按“现状”（AS IS）提供，不附带任何明示或默示的担保。
- 在任何情况下，ETOS 官方及开发者均不对任何直接、间接、附带、特殊、惩罚性或后果性损害承担任何责任。
- 因使用或无法使用本软件，或因投屏、录屏、传播的内容产生的任何版权、隐私、名誉或其他法律纠纷与损失，均由用户自行承担，官方不承担任何责任。
