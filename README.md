# ET Mirror（ETOS）· 局域网 / 中继远程实时投屏

> 同一局域网内，把「服务端」的屏幕与系统实时声音低延迟实时投到「客户端」；配置自部署中继服务器后，还可以跨网络远程观看。**默认不配置中继，只支持局域网直连**；Dart + Flutter 一套代码，覆盖 Android / Windows / Linux / macOS，另附可自部署的 ET Relay 中继服务器。

- 当前版本：**1.2.3**（ETOS）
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
├─ flutter_webrtc：getDisplayMedia(视频+系统音频) → Offer 发起方   ├─ flutter_webrtc：answer + 渲染 RTCVideoView + 播放远端音频
└─ UI：二维码 / 4 位配对码 / 实时监控 / 观看端列表    └─ UI：附近设备列表 / 配对码输入 / 播放器 / 遥控器 / 设置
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
| C → S | `{"op":"pair","code":"1234","device":"设备名","via":"qr"\|"lan","cid":"...","quality":"auto","pairToken":"..."}` | 配对请求（扫码带配对码；已配对设备可携带 32 位持久 `pairToken` 且 code 可为空） |
| S → C | `{"op":"pair_denied","reason":"code_mismatch"\|"token_invalid"\|"capture_failed"}` | 拒绝配对（令牌失效时客户端清除本地令牌并提示重新输入配对码） |
| S → C | `{"op":"pair_ok"}`（扫码时带 `"via":"qr"`） | 配对码正确或持久令牌有效即直接放行，无需服务端人工确认 |
| S → C | `{"op":"offer","sdp":"v=0..."}` | 服务端是媒体源，由服务端 `createOffer` |
| C → S | `{"op":"answer","sdp":"v=0..."}` | 客户端回 `answer` |
| 双向 | `{"op":"ice","candidate":"candidate:...","sdpMid":"0","sdpMLineIndex":0}` | Trickle ICE |

- 配对码是服务端每次启动/刷新随机生成的 4 位数字；配对码不对直接 `pair_denied(code_mismatch)`，不打扰服务端用户。
- **1.2.3 配对规则（无人工确认 + 一次配对永久免输）**：配对请求携带 `cid`（客户端持久化的匿名设备 ID）、`quality`（期望画质）、`via` 与可选的 `pairToken`（32 位十六进制持久配对令牌）。
  - **正确配对码直接连接**：服务端校验 4 位配对码正确即 `pair_ok` 并推流，**不再弹出服务端确认框**；扫码（`via=qr`）与局域网输入配对码一视同仁，局域网内搜索到的设备只需第一次输入服务端显示的配对码，无需对方再点允许。
  - **持久配对令牌**：首次配对成功时服务端生成/轮换 32 位令牌并通过 `pair_ok` 下发给客户端，双方分别持久化到 `trusted_client_tokens_v1`（服务端按 `cid` 保存）与 `trusted_server_tokens_v1`（客户端按服务端 ID 保存）。
  - **下次免输入**：再次点击同一设备时客户端携带已保存令牌（空 code）发起 `pair`，服务端校验令牌有效直接 `pair_ok`；令牌失效时返回 `pair_denied(token_invalid)`，客户端清除旧令牌并提示重新输入当前配对码即可重新获得令牌。
  - 首次建连服务端直接采用 `pair` 里携带的 `quality` 档位编码，不再先按「自动」连接后再重建连接，减少一次协商、连接更快、不卡顿。
  - 旧版配对确认弹窗代码保留在 UI 中但运行时不再触发。
- 未知 `op` 一律忽略。

### 1.3 二维码

```
etmirror://pair?id=<服务端uuid>&ip=<服务端IP>&port=45679&code=<4位数字>
```

- 服务端用 `qr_flutter` 渲染二维码（白底黑码保证识别率）
- 客户端 Android 使用系统 CameraX 预览 + 纯 Dart `zxing2` 解码 Y 平面中心区域（不引入 ML Kit / GMS，安装包更小、启动更快），扫到后自动填入 ip/port/code 并直接发起配对；桌面端没有摄像头时扫码按钮退化为「手动配对」弹窗（输入地址/端口/配对码）

### 1.4 WebRTC

- `flutter_webrtc`：未配置中继时 `iceServers` 为空数组，只用 host candidate 局域网直连；配置中继后按开关注入 STUN（UDP 打洞）与 TURN（中继转发，HMAC-SHA1 临时凭证）
- 视频约束：桌面端 `{video: {mandatory: {frameRate: 30}, cursor: 'always', deviceId: {exact: '<桌面屏幕源ID>'}}, audio: true}`，**1.2.3 修复**：Windows/Linux 先调用 `desktopCapturer.getSources(types:[SourceType.Screen])` 刷新屏幕源列表并显式传入源 ID，首次捕获失败自动刷新源列表重试一次，解决 Windows 电脑端 `source not found!` 导致无法申请录屏/无法进入监控、客户端报「服务端录屏失败」的问题；Android 仅用 `{video: {mandatory: {frameRate: 30}, cursor: 'always'}, audio: true}`（无屏幕音频轨时回退 `getUserMedia(audio)` 采集麦克风）。
- **实时声音（1.2.3 新增）**：桌面端 `getDisplayMedia({audio: true})` 在 Windows 走系统 loopback、Linux 走 PulseAudio monitor，服务端日志 `ET Mirror: 已捕获系统实时声音（屏幕流回环音频）`；服务端在视频 transceiver 后新增音频发送 transceiver（最高 128 kbps、最低 24 kbps、high 优先级），客户端 `onTrack` 识别远端音频轨并自动播放，Android 调用 `Helper.setSpeakerphoneOn(true)` 使用扬声器，支持静音与音量调节。
- 入口 `main()` 在创建任何 PeerConnection 前启用 `zeroPlayoutDelay`（解码即播，不等抖动缓冲）与 `enableWARP`（DTLS 搭 ICE 绑定，建连约 6 RTT→2 RTT，开启 DSCP）
- 发送端编码参数：30fps 上限、2Mbps 上限、128kbps 下限、`maintain-framerate`，并在 offer 发出后异步 `setParameters`，不阻塞首轮协商；answer 先发再后台补加先到 ICE；渲染器与 PeerConnection 并行初始化
- 客户端 `getStats()` 每秒轮询一次，显示 `宽×高 · fps · RTT ms`；仅在数值变化时刷新状态，投屏期间暂停局域网扫描

### 1.5 中继远程（自部署 ET Relay，1.2.3 新增）

- 架构：`ET Relay` 是纯 Dart 单文件服务器，同时提供 **设备目录 API**（`GET /api/devices`，需 `x-et-key`）、**WebSocket 信令中继**（`/ws`）与健康检查（`/health`）；STUN/TURN 由一键脚本安装的 **coturn** 提供（`use-auth-secret` 临时凭证，与中继共用同一个 Key），中继自身也内置 STUN 应答器（`--stun-port`，默认 UDP 3478；设为 0 关闭）作为兜底
- 默认关闭：服务端与客户端未配置中继时只扫描/直连局域网，不发起任何公网请求
- 服务端：设置页「连接中继器」弹窗填写 ID 服务器、中继服务器、API 服务器、Key，并可开关「启用 UDP 打洞 / 启用 IPv6 P2P 连接 / 启用 WebRTC P2P 连接」；确认后立即持久化并常驻连接中继，注册本机 9 位远程 ID（自动生成、持久化）；中继在线时客户端即使不在同一局域网也能发现并配对
- 客户端：设置页同样提供「连接中继器」弹窗；配置后每 5 秒轮询 `/api/devices`，把在线远程服务端与局域网设备合并展示（远程卡片带「远程」徽章、显示 `远程设备 · 中继 ID xxxxxxxxx`，排在前面）；点击远程卡片后用中继 WebSocket 建立虚拟连接完成配对码/持久令牌校验（无需服务端人工确认）、SDP/ICE 交换
- 媒体路径：默认 P2P 优先（host / srflx 打洞成功后直连，失败自动回落 TURN 中继转发）；关闭「启用 WebRTC P2P 连接」后强制 `iceTransportPolicy=relay` 走 TURN；IPv6 candidate 跟随开关放行/过滤；播放页统计显示当前媒体路径（直连 / P2P 打洞 / 中继转发）
- 中继掉线自动重连（1/2/4/8 秒退避），客户端在中继或服务端离线时给出中文错误并恢复轮询；服务端配置中继后无论距离多远（例如美国 ↔ 澳大利亚）都可通过同一中继完成信令转发，P2P 打洞失败自动回落 TURN
- 消息封装：中继服务器只做透明转发——host 注册 `?role=host&id=<远程ID>&name=<设备名>`；client 连接 `?role=client` 后发 `{"op":"connect","target":"<远程ID>"}`；随后中继把双方二进制/文本消息包装为 `{"relay":"msg","cid":"..","data":...}` 原样送达；连接/断开用 `relay: open/close/host_offline/host_closed` 控制帧通知


---

### 1.6 画质切换、自动横屏与低延迟（1.2.3）

- **画质档位**：`auto`（自动）、`4k`（4K 原画，最高 20 Mbps）、`1080p`（8 Mbps）、`720p`（4 Mbps）、`480p`（约 1.2 Mbps）；在客户端播放页顶栏「画质」菜单随时切换，档位保存为下次默认值，并在配对请求中下发，连上即按该档位出图，避免二次重协商。
- **真实生效方式**：服务端按每个观看端独立计算 `scaleResolutionDownBy`（源高/目标高）与码率/帧率上限，通过 `addTransceiver(sendEncodings)` 建立独立编码；切换画质时复用同一屏幕捕获流、只重建该客户端的 PeerConnection 并在原信令连接上重新 offer/answer，不影响其他观看端，也不会再次弹出录屏授权。多台设备可同时使用不同画质互不干扰。
- **自动横屏与缩放**：客户端进入播放页时自动申请横屏并进入沉浸式全屏（手机端）；支持**双击 1×/2× 放大**、右下角「放大/1×」按钮、双指缩放（最高 4×）与放大后拖动查看细节；退出播放页恢复竖屏。
- **低延迟与流畅性**：入口创建任何 PeerConnection/渲染器之前启用 `zeroPlayoutDelay`（零抖动缓冲、解码即播）与 `enableWARP`（DTLS 搭 ICE 绑定、约 6 RTT 缩短到 2 RTT）；屏幕捕获共享单流（30fps），多观看端复用同一采集源；首连不重建连接；所有旧连接迟到回调均做 `pc` 身份校验，避免切换画质或重连时串帧、卡顿。
- **画质档位说明**：选择「480P 流畅」时目标为最高 854×480（16:10 屏幕约 768×480），低性能设备或高负载时编码器可能进一步自适应降低分辨率以维持帧率，属于正常带宽/CPU 自适应。

## 2. 功能清单（1.2.3）

### 2.1 服务端（画面源）

- 首页左侧：扫码配对卡片（二维码 + 4 位大号配对码 + 「刷新配对码」按钮），窄屏自适应尺寸；左上角为 **ETOS** 品牌徽标与**服务端角色图标**（白色手机 + 发送信号波）
- 首页右侧：房间名（默认 `ETOS Mirror`）、本机地址 `ip:wsPort`、状态（等待开始监控 / 正在启动实时监控 / 实时监控中）、当前连接数、观看端设备列表、「停止监控」按钮；**启动约 350ms 后自动进入实时监控**，即使没有客户端也持续采样屏幕，新客户端接入可直接复用画面流；所有观看端断开后继续监控，只有用户手动「停止监控」才结束
- **配对无需人工确认（1.2.3）**：客户端输入正确配对码或携带有效持久令牌即直接 `pair_ok` 并推流；服务端不再弹确认框，旧确认队列/弹窗代码保留但运行时不再触发
- 实时监控中：每条配对成功的连接建立一条 PeerConnection 推流（30fps 上限、2Mbps 上限、128kbps 下限、MAINTAIN_FRAMERATE 降级策略、包含鼠标指针），同时发送系统实时音频（128 kbps 上限 / 24 kbps 下限，high 优先级）；主界面、窗口标题、托盘提示与 Android 常驻通知均显示「实时监控中」/「已开始实时监控 · 正在同步投屏」
- 设置页：
  - 修改房间名（持久化）
  - **连接中继器（1.2.3 新增）**：状态点与状态文案（未配置（仅局域网直连）/ 正在连接 / 已连接中继服务器 · 远程 ID xxxxxxxxx / 错误原因）、中继服务器地址、模式摘要、远程 ID、在线数；「连接中继器」按钮打开配置弹窗（含「清除中继配置（仅使用局域网）」）；首页信息面板在中继配置后同步显示中继状态
  - 设备信息（房间 ID / 本机地址 / UDP 发现端口 / 版本 v1.2.3）
  - **版本与更新**：显示当前版本、更新来源、更新对象（仅更新服务端，不会更新成客户端），提供「检查更新」按钮
  - **许可协议与免责声明**：中文协议全文页 + 打开 GitHub 仓库
  - 关于：ET Mirror 服务端 · 版本 1.2.3 · ETOS 出品 · 版权所有 © 2027 ETOS
- 桌面端外壳：`window_manager` + `tray_manager`：默认窗口 1040×720（最小 780×560），窗口标题 `ETOS · ET Mirror 服务端`；托盘菜单「显示主界面 / 退出」；关闭按钮与托盘退出均走二次确认（最小化到托盘 / 取消 / 退出）
- Android 专属（server flavor）：
  - 启动后先弹出系统录屏授权（`Helper.requestCapturePermission(fullScreenOnly:true)` 保存 MediaProjection token），授权成功后启动前台服务 `ScreenShareService`（`foregroundServiceType=mediaProjection`，常驻通知标题「ETOS Mirror 服务端」、正文「实时监控中 · 正在同步投屏」），再调 `getDisplayMedia` 复用该 token 开始捕获
  - 通知栏「停止监控」/「关闭」→ `CloseConfirmActivity` 二次确认 → 确认后回调 Dart 停止监控
  - 设置页「后台保活」：忽略电池优化白名单（检查/申请）、厂商自启动设置跳转
  - 权限：`INTERNET`、`ACCESS_NETWORK_STATE`、`ACCESS_WIFI_STATE`、`CHANGE_WIFI_MULTICAST_STATE`、`RECORD_AUDIO`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_MEDIA_PROJECTION`、`POST_NOTIFICATIONS`、`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`；并显式移除 camera 插件可能合并进来的 `CAMERA`

### 2.2 客户端（观看端）

- 附近设备列表：启动即自动扫描，同时后台预热渲染器；显示房间名 + `ip:port`；首个结果自动聚焦（方向键选择、OK 键连接、返回键退出）；顶部提供「刷新」「扫码配对」「设置」，手机窄屏自动折成两行不再裁切「设置」
- 客户端角色图标：白色显示器 + 接收箭头 + 信号波（Android 启动图标、桌面窗口/托盘图标、应用内徽标统一使用）
- 点击房间 → 已配对过的服务端直接使用持久令牌免输配对码连接；首次连接弹出 4 位配对码输入框（自动聚焦、大号等宽数字），输入服务端显示的配对码后点「连接」或回车即可，无需服务端再确认
- 连接过程全屏状态页：正在连接服务端 / 等待服务端确认 / 正在建立画面通道（可取消）；WebSocket 连接失败 350ms 后自动重试一次，单次连接超时 6 秒、整体 8 秒，并在超时页给出 `ip:port` 与「在服务端 Windows 防火墙放行 TCP 45679」的排障提示
- 播放页：`RTCVideoView` 全屏黑底等比居中渲染并实时播放远端声音；桌面端顶部渐变信息条（ETOS 徽标、房间名、分辨率 · 帧率 · 延迟、画质按钮、断开按钮）；手机端隐藏顶部统计栏，默认自动画质，按返回键呼出「遥控器」浮层（房间名、延迟与声音状态、画质五档、静音与音量滑块、放大/还原、断开投屏），关闭面板时保留右下角放大按钮
- 失败页：按原因给出中文提示，提供「扫码配对」「返回列表」
- **扫码配对（1.2.3）**：点击「扫码配对」扫描服务端二维码后，自动读取二维码内配对码与地址并直接连接，`via=qr` 服务端直接放行；局域网搜索到的设备首次需输入配对码（无需对方允许）并获取持久令牌，之后点击设备直接观看
- **画质切换（1.2.3）**：桌面端播放页顶栏「画质」按钮、手机端遥控器面板提供 自动 / 4K 原画 / 1080P 超清 / 720P 高清 / 480P 流畅 五档，切换后服务端按会话独立重协商并返回实际分辨率；桌面顶栏实时显示解码分辨率、帧率、延迟、链路与当前档位，手机端在遥控器中显示延迟。
- **自动横屏与缩放（1.2.3）**：手机端进入播放页自动申请横屏 + 沉浸式全屏；双击画面在 1×/2× 间切换，点击右下角「放大 / 1×」按钮或遥控器里的放大按钮同样切换，支持双指缩放（1×–4×）与拖动；退出播放页恢复竖屏。
- **一次配对永久免输（1.2.3）**：客户端本地持久化匿名设备 ID（`cid`）与服务端 ID 对应的 32 位配对令牌；首次配对成功后再次选择该服务端直接凭令牌连接，无需输入配对码、也无需服务端确认；令牌失效自动清除并提示重新输入一次当前配对码。
- **实时声音（1.2.3 新增）**：播放远端视频同时播放服务端传回的系统声音，手机默认扬声器外放；遥控器/播放页支持静音切换与音量调节，日志出现 `收到远端实时音频轨，开始播放声音` 与 `已收到远端实时音频数据包（有声播放正常）`。
- **设置页**：关于（版本 1.2.3、ETOS 版权）、版本与更新（**只检查并更新客户端**）、许可协议与免责声明、打开 GitHub 仓库；**连接中继器（1.2.3 新增）**：与参考工具风格一致的「ID / 中继服务器」弹窗，字段为 ID 服务器、中继服务器、API 服务器、Key 及三个开关，配置后显示「已连接中继服务器 · 发现 N 台远程服务端」，设备列表合并展示远程与局域网设备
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

### 2.4 品牌、版权与许可协议（1.2.3）

- 角色图标：服务端 = 手机发送信号，客户端 = 屏幕接收信号，Android mipmap、Windows `.ico`、Linux 桌面/托盘、应用内徽标统一

- 界面左上角徽标：`ETOS`（服务端首页、设置页、许可协议页、客户端列表/连接/播放/扫码/设置页均展示）
- 窗口标题、Android 桌面应用名：`ETOS Mirror 服务端` / `ETOS Mirror 客户端`
- 版权声明（中文）：`版权所有 © 2027 ETOS 保留所有权利`
- 许可协议：中文《ET Mirror 软件许可协议与免责声明》，涵盖许可范围、使用须知、免责声明（官方对任何直接/间接/附带/惩罚性/后果性损害不承担责任；投屏内容引发的版权、隐私等纠纷由用户自行承担；赔偿责任上限为 0 元）、第三方开源组件、适用法律等；仓库根目录 `LICENSE`，应用内可查看全文

### 2.5 APK 加固（1.2.3）

- Dart AOT 符号混淆：`flutter build apk --obfuscate --split-debug-info=build/symbols/<role>`
- R8 代码混淆 / 压缩 + 资源压缩：`isMinifyEnabled = true`、`isShrinkResources = true`，规则见 `android/app/proguard-rules.pro`（保留 Flutter、flutter_webrtc、Kotlin 协程相关类；已移除 mobile_scanner / MLKit 规则，CameraX 规则由 AAR 自带）
- release 签名（V2/V3）沿用 `android/key.properties` + `android/keystore/etmirror-release.jks`

### 2.6 桌面端通用

- 深色主题（底 `#0D1117`、主色 `#1F6FEB`），`material_symbols_icons` 图标
- 机器 `hostname` 过长时设备名展示截断到 32 字符加省略号

### 2.7 连接中继器配置弹窗（服务端 / 客户端一致，1.2.3 新增）

- 设置页 →「连接中继器」弹出深色对话框：
  - 标题「连接中继器」，服务端额外显示「本机远程 ID：xxxxxxxxx」；右上角「复制全部」可一键复制当前配置
  - 输入项：**ID 服务器**（如 `relay.example.com` 或 `1.2.3.4:45680`）、**中继服务器**、**API 服务器**（可留空，由 ID 服务器推导 `http://<ID服务器>`，使用 HTTPS/WSS 时填 `https://...`）、**Key**（至少 8 位可见 ASCII）
  - 开关：**启用 UDP 打洞**（注入 `stun:<服务器>:3478`）、**启用 IPv6 P2P 连接**（放行/过滤 IPv6 ICE candidate）、**启用 WebRTC P2P 连接**（关闭后强制 TURN 中继转发）
  - 校验：ID 服务器与中继服务器至少填一项；地址仅允许域名 / IPv4 / IPv6 / 可选端口 / http(s) 或 ws(s) 前缀；不合法时弹窗内红色提示，不关闭
  - 「清除中继配置（仅使用局域网）」：清空配置并立即断开中继
  - 「取消」/「确认」：「确认」后立即保存到本地并热生效（服务端重连中继并更新注册信息；客户端立即重新轮询远程设备列表），无需重启软件
- 桌面端、Android、Windows、Linux 共用同一套 `RelayConfig` 模型、`RelayConfigPanel` 展示组件与校验逻辑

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
│  │  ├─ relay_config.dart                    # 中继配置模型、地址推导、ICE/STUN/TURN 凭证（1.2.3）
│  │  └─ relay_host.dart                      # 服务端常驻中继 WebSocket 客户端（1.2.3）
│  ├─ app/relay_ui.dart                       # 连接中继器弹窗与设置页状态面板（1.2.3）
│  ├─ relay/relay_server.dart + main.dart     # 自部署 ET Relay 中继服务器（ID/目录/WebSocket 信令中继，1.2.3）
│  ├─ server/                                 # 服务端核心、desktop_capture(桌面屏幕源枚举与约束)、控制器、UI、设置页、Windows 防火墙、Android 原生桥
│  ├─ client/                                 # 客户端核心、控制器、UI、设置页、扫码页
│  └─ desktop/desktop_shell.dart              # 窗口、托盘、关闭二次确认
├─ android/                                   # Gradle（flavor server/client）、加固规则
├─ linux/ windows/ macos/                     # 桌面 runner
├─ packaging/                                 # linux / windows / macos / relay(deploy_relay.sh+README) 打包与部署脚本
├─ .github/workflows/build-windows.yml        # GitHub Actions：Windows 服务端/客户端/中继原生构建并发布 Release
├─ update.json                                # 检查更新清单（各角色独立）
├─ LICENSE                                    # 中文许可协议与免责声明
├─ assets/ screenshots/ tool/ test/
```

---

## 4. 发布产物与安装（1.2.3）

### 4.1 GitHub Releases（推荐下载渠道）

| 角色 | 标签 | 包含产物 |
| --- | --- | --- |
| 服务端 | `server-v1.2.3` | 3 个 Android APK、Windows 安装包 + 便携包、Linux deb + tar.gz |
| 客户端 | `client-v1.2.3` | 3 个 Android APK、Windows 安装包 + 便携包、Linux deb + tar.gz |
| 中继服务器 | `relay-v1.2.3` | `et-relay-server-linux-x64`（免安装）、`et-relay-server-windows-x64.exe`、`deploy_relay.sh`（Linux 含 coturn 一键部署）、`deploy_relay.ps1`（Windows 管理员一键部署）、3 个 Android 中继端 APK、`README.md` |

- 发布页：<https://github.com/ETQWFD/ET-Mirror/releases>
- 每个 Release **只包含一个角色的产物**，与软件内“检查更新”的跳转规则一致
- 所有产物同时提供 `SHA256SUMS.txt` 校验清单

### 4.2 Windows（x64 EXE 原生构建，NSIS 安装包）

- `ET-Mirror-Server-Setup-1.2.3-x64.exe`：**NSIS 3 安装包**，`RequestExecutionLevel=admin`，默认安装到 `Program Files\ETOS Mirror\ETOS Mirror 服务端`，创建开始菜单与桌面快捷方式；安装/卸载自动添加/清理 Windows 防火墙入站规则（TCP 45679 / UDP 45678）；`ETMirrorServer.exe` 启动时检测管理员令牌，未提权则通过 `ShellExecuteW("runas")` 自动以管理员身份重启自身，**每次运行都会自动获取管理员权限**（保障防火墙规则与系统级录屏捕获；用户取消 UAC 时仍可以普通权限继续运行）
- `ET-Mirror-Client-Setup-1.2.3-x64.exe`：NSIS 普通权限安装包（`RequestExecutionLevel=user`），安装到 `%LOCALAPPDATA%\Programs\ETOS Mirror\ETOS Mirror 客户端`
- `ET-Mirror-Server-1.2.3-windows-x64-portable.zip` / `ET-Mirror-Client-1.2.3-windows-x64-portable.zip`：免安装便携包，解压后运行 `ETMirrorServer.exe`（会请求管理员） / `ETMirrorClient.exe`
- 安装脚本：`packaging/windows/etmirror.nsi`（NSIS 3 Unicode，服务端 `RequestExecutionLevel admin`、客户端 `user`）；构建脚本 `packaging/windows/build_windows.ps1` 按角色写入编译期角色开关 `windows/runner/role_config.h`（仅服务端启用启动自动提权）并调用 `makensis`
- 构建方式：GitHub Actions `windows-latest` 运行器原生 `flutter build windows --release`（云主机不接触用户本地系统，也不依赖本地 Windows 环境），工作流见 `.github/workflows/build-windows.yml`

### 4.3 Linux（x86_64）

| 角色 | deb | 免安装 tar.gz |
| --- | --- | --- |
| 服务端 | `et-mirror-server_1.2.3_amd64.deb` | `et-mirror-server-1.2.3-linux-x64.tar.gz` |
| 客户端 | `et-mirror-client_1.2.3_amd64.deb` | `et-mirror-client-1.2.3-linux-x64.tar.gz` |

```bash
sudo apt install ./et-mirror-server_1.2.3_amd64.deb
sudo apt install ./et-mirror-client_1.2.3_amd64.deb
```

- deb 安装到 `/opt/et-mirror/{server,client}/`，注册桌面菜单项（`ETOS Mirror 服务端/客户端`）与 hicolor 图标，创建 `/usr/bin/et-mirror-{server,client}` 符号链接
- 依赖：GTK3、libayatana-appindicator3、libepoxy、libgbm、libegl、X11/XCB 相关库；推荐安装 PulseAudio 或 PipeWire（WebRTC 初始化与系统实时声音回环捕获需要）

### 4.4 Android（按 ABI 拆分，release 加固签名包）

| 角色 | 文件 |
| --- | --- |
| 服务端 | `ET-Mirror-Server-1.2.3-{arm64-v8a,armeabi-v7a,x86_64}.apk` |
| 客户端 | `ET-Mirror-Client-1.2.3-{arm64-v8a,armeabi-v7a,x86_64}.apk` |
| 中继端 | `ET-Mirror-Relay-1.2.3-{arm64-v8a,armeabi-v7a,x86_64}.apk` |

- 推荐 `arm64-v8a`（64 位真机）；`armeabi-v7a` 给 32 位老机；`x86_64` 给模拟器；同一角色三选一
- 三个 flavor 的 `applicationId` 不同（`com.et.etmirror.server` / `com.et.etmirror.client` / `com.et.etmirror.relay`），可同时安装
- 版本：versionName `1.2.3`；`--split-per-abi` 自动生成 versionCode：`arm64-v8a` `4008`、`armeabi-v7a` `3008`、`x86_64` `6008`（上一版为 `4007/3007/6007`，可覆盖升级）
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

- 方式一（自动化，推荐）：GitHub 仓库 Actions → `Build Windows packages` → Run workflow，输入版本号 `1.2.3`；工作流在 `windows-latest` 上编译、打包并上传到 `server-v1.2.3` / `client-v1.2.3` 以及中继 `relay-v1.2.3` Release
- 方式二（本机 Windows 10/11 x64，安装 Flutter 3.47.7 + VS 2022 C++ 桌面开发 + NSIS 3（makensis））：

```powershell
powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role server -Version 1.2.3
powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role client -Version 1.2.3
```

### 5.4 macOS

```bash
bash packaging/macos/build_dmg.sh server 1.2.3
bash packaging/macos/build_dmg.sh client 1.2.3
```

### 5.5 测试与检查

```bash
flutter analyze
flutter test            # 51 个用例：更新服务、虚拟网卡过滤、窄屏/手机遥控器布局、扫码解码、中继配置/凭证/SDP/ICE、中继服务器端到端（含内置 STUN）、配对令牌与免确认、Windows 屏源选择
```

### 5.6 中继服务器（ET Relay）

```bash
# Linux x64 单文件可执行（纯 Dart AOT）
dart compile exe lib/relay/main.dart -o dist/relay/et-relay-server-linux-x64

# 本机试运行（Key 至少 8 位；--port 默认 45680）
./dist/relay/et-relay-server-linux-x64 --key "你的密钥" --port 45680
curl http://127.0.0.1:45680/health
curl -H "x-et-key: 你的密钥" http://127.0.0.1:45680/api/devices
```

- 云服务器一键部署（同时安装中继服务器与 coturn STUN/TURN）：把 `packaging/relay/deploy_relay.sh`、`et-relay-server-linux-x64` 放到服务器同一目录，执行 `sudo bash deploy_relay.sh`；详细参数、端口放行、Nginx HTTPS/WSS 反代与运维命令见 [`packaging/relay/README.md`](packaging/relay/README.md)
- Windows 中继 `et-relay-server-windows-x64.exe` 由 GitHub Actions 原生构建（内置 STUN 与 ID/目录/信令中继），配合 `deploy_relay.ps1` 管理员一键部署 coturn、防火墙与开机任务；也可在 PowerShell 管理员窗口执行 `powershell -ExecutionPolicy Bypass -File deploy_relay.ps1 -Key "你的Key"`
- Android 手机中继端：`flutter build apk --release --split-per-abi --flavor relay -t lib/main_relay.dart --obfuscate --split-debug-info=build/symbols/relay`，安装后填写同一个 Key 点启动，前台服务保活并显示连接统计

---

## 6. 已知限制与注意事项

1. **macOS 首次录屏**：需到「系统设置 → 隐私与安全性 → 屏幕录制」授权后重启应用，否则捕获失败（应用内会有提示）。
2. **Windows 防火墙**：服务端启动 1.2 秒后自动检查 `ETOS-Mirror-Server-TCP-45679` / `ETOS-Mirror-Server-UDP-45678` 入站规则；缺失时（首次启动）自动请求一次 UAC 提权添加，失败则首页显示警告卡与「一键放行端口」按钮。安装版在安装阶段即以管理员权限写入规则，卸载时移除。
3. **Windows 真机验证边界**：Windows 安装包由 GitHub 官方 Windows 运行器原生构建并做“进程启动存活”冒烟测试；本云主机为 Linux，无法代替 Windows 真机验证界面与投屏，如遇问题请反馈。
4. **Android 真机**：APK 已通过 aapt2/apksigner 校验包名、权限、签名与加固配置，未在实体手机上点测；模拟器/真机测试时请允许录屏、通知与相机（客户端）权限。
5. **APK 签名**：内置演示签名密钥不随公开仓库分发；自行从源码构建如需一致签名请恢复自己的 keystore。
6. **检查更新依赖网络**：应用需能访问 `raw.githubusercontent.com` / `github.com`；网络不可达时手动检查会给出中文提示，不影响局域投屏功能。
7. **更新清单维护**：发布新版本时需同步更新仓库根目录 `update.json` 中对应角色的 `version` 与 `downloads` 地址。
8. **远程观看需要自部署中继**：官方不提供公共中继服务器；默认不配置中继时仅支持局域网。远程观看要求服务端与客户端配置同一个中继地址与 Key，并在云服务器安全组放行 TCP 45680、TCP/UDP 3478 与 UDP 49160–49200；若网络严格限制 UDP，请在弹窗中关闭「启用 WebRTC P2P 连接」强制 TURN TCP/UDP 中继。
9. **中继部署脚本验证边界**：`deploy_relay.sh` 已通过 `bash -n` 语法检查，但本云主机无 root 权限且无可用的 systemd 环境，未能在云主机内完整执行 apt 安装 coturn 与 systemd 启动；请在目标 Debian/Ubuntu 服务器上执行并按脚本末尾提示核对服务状态。TURN 凭证算法已用 RFC 5766 官方测试向量做单元测试，UDP 打洞/强制中继的真实公网链路需在部署后于不同网络的两台设备间验证。
10. **中继配置校验**：修改中继配置后立即生效；若填写的 Key 与服务端部署时不一致，中继会返回 401，界面显示「Key 错误或未授权」之类的中文提示。

---

## 7. 验证记录（云主机，2027-01-02）

### 1.2.3（2027-01-02）
- `flutter analyze`：No issues found；`flutter test`：51 项全部通过（新增配对令牌/空 code 令牌请求、内置 STUN、手机隐藏统计/返回键遥控器面板/面板切换 4K 等用例）。
- 实时声音实机验证（Linux Xvfb 双屏 1280×800 + PulseAudio `et_null` 空设备循环播放 440 Hz 提示音）：服务端启动日志出现 `ET Mirror: 已捕获系统实时声音（屏幕流回环音频）`；客户端输入服务端配对码 6935 后日志出现 `收到远端实时音频轨，开始播放声音` 与 `已收到远端实时音频数据包（有声播放正常）`，确认客户端实际收到音频包。
- 免确认与永久免输实机验证：客户端输入 6935 点连接后直接进入投屏，服务端全程无确认弹窗，日志 `配对通过 ... via=false cid=66c7ba95-... code tokenIssued`；双方本地 `shared_preferences.json` 分别写入 `trusted_client_tokens_v1`（按 cid）与 `trusted_server_tokens_v1`（按服务端 ID），令牌值一致。点击断开后再次点击同一设备直接连接、未弹出配对码输入框，服务端日志变为 `via=false ... token tokenIssued`，客户端再次出现两条音频日志。
- Linux 正式包：`packaging/linux/build_linux.sh all` 产出 1.2.3 tar.gz + deb 四个包；Linux 中继二进制重新编译为 `et-relay-server-linux-x64` 并通过 `--version`（ET Relay 1.2.3）与 `--check` 自检。
- Android 正式包：`flutter build apk --release --split-per-abi --obfuscate` 构建服务端/客户端/中继端三个 flavor 共 9 个 APK；`aapt dump badging` 校验 versionName 均为 `1.2.3`、versionCode 为 `4008/3008/6008`，包名 `com.et.etmirror.server` / `com.et.etmirror.client` / `com.et.etmirror.relay`，应用名分别为「ETOS Mirror 服务端」「ETOS Mirror 客户端」「ET Relay 中继端」；中继端声明 `FOREGROUND_SERVICE` 与 `FOREGROUND_SERVICE_SPECIAL_USE` 权限。体积（arm64/v7/x64）：服务端 31.75/23.44/37.14 MB，客户端 32.21/24.00/37.67 MB，中继端 31.14/22.75/36.46 MB。
- Windows CI：GitHub Actions 运行 `53234556717` 成功（`build-relay` 2m24s、`build-windows` 8m46s），产出 `ET-Mirror-Server-Setup-1.2.3-x64.exe`、`ET-Mirror-Client-Setup-1.2.3-x64.exe`（PE32 Nullsoft Installer）与两个便携 zip、新版中继 exe 与 `deploy_relay.ps1`；已归档到 `dist/windows/`、`dist/relay/` 并上传 Release。
- 线上校验：`update.json` 与官网均已更新到 1.2.3；`update.json` 三端 22 个下载地址 + 官网 Release 链接共 28 个 URL 全部 HTTP 200。
- 交付目录：`ET-Mirror-1.2.3/`；GitHub Release `server-v1.2.3` / `client-v1.2.3` / `relay-v1.2.3`；官网 `https://etqwfd.github.io/ET-Mirror/`。

### 1.2.2
- 画质重协商实测：服务端 Xvfb 1280×800，客户端预置 480P 后连接，服务端日志 `quality ... -> 480p (renegotiated, scale=1.67, source=1280x800)`，客户端显示「画质 480P 流畅」、实际解码 384×240（4 核云主机软件编码器进一步 CPU 自适应）、24 fps；同一服务端同时连接第二台 1080P 客户端，服务端 `-> 1080p (renegotiated, scale=1.00, source=1280x800)`，客户端 1280×800 · 25 fps，第一台仍保持 480P 投屏互不影响，服务端首页显示「投屏 2 台」。
- 播放交互实测：播放页双击视频在 1×/2× 间切换（右下角按钮同步变为 `1×`），放大后画面可拖动；重新进入播放页恢复 1×。
- 受信任设备：单元测试覆盖 `cid`/`quality` 解析、无效输入清理、扫码/已信任自动放行、陌生设备必须确认（1.2.2 规则），全部 49 项 Flutter 测试通过；`flutter analyze` 无告警。1.2.2 正式 Linux bundle 双 Xvfb 实机复测：首次局域网连接输入 6221 仍弹服务端确认框；确认后断开重连，再次输入 6221 直接投屏、服务端无确认弹窗；重启服务端（配对码变为 6935）并重启客户端（预置画质 480P）后再次连接，服务端从 `trusted_clients_v1` 恢复受信任设备并直接放行，日志仅一次 `-> 480p (renegotiated, scale=1.67, source=1280x800)`（无 auto→480p 二次重建），客户端显示「384×240 · 28 fps · 0 ms · 直连 · 480P」，服务端显示「投屏 1 台」。
- Linux 正式包：重新执行 `bash packaging/linux/build_linux.sh all`（打包前清理角色构建目录，修正 CMake `ET_ROLE` 缓存导致可执行文件名错误的问题），产出 tar.gz + deb 四个 1.2.2 包。
- 中继：Linux 单文件二进制重新编译并通过 `--version`、`--check`、TLS 自检与 HTTPS/WSS 实测（见交付说明）。
- Android / Windows / Release / 官网 / update.json：见交付目录 `ET-Mirror-1.2.2` 与 GitHub Release `server-v1.2.2`、`client-v1.2.2`、`relay-v1.2.2`；官网 `https://etqwfd.github.io/ET-Mirror/`。

### 1.2.1

- `flutter analyze`：No issues found
- `flutter test`：37 个用例全部通过（原有 30 项 + 新增 `test/pair_via_and_capture_test.dart` 7 项：扫码 `qr` / 局域网 `lan` / 未知 `via` 解析、协议常量与错误文案、Windows 桌面屏幕源选择、显式 `deviceId.exact` 约束、空源退化约束）
- Windows 录屏根因修复：`flutter_webrtc` 1.8.0 在 Windows 上 `getDisplayMedia` 默认 `source_id="0"` 且 `FindSource` 仅查找已缓存源，未先枚举桌面源会抛 `source not found!` 导致服务端录屏失败；现新增 `lib/server/desktop_capture.dart`，在 Windows/Linux 捕获前先调用 `desktopCapturer.getSources(types:[SourceType.Screen])` 取真实屏幕源 ID 并以 `deviceId:{exact:<id>}` 传给 `getDisplayMedia`，首次失败延迟 400ms 刷新源再重试一次（Linux Xvfb 实测该路径可正常出图）
- 扫码免确认配对（Linux 联调，Xvfb :77 服务端自动进入「实时监控中」，配对码 7369）：
  - 发送 `{"op":"pair","code":"7369","device":"QR测试客户端","via":"qr"}`：服务端不弹确认框，立即返回 `pair_ok{"via":"qr"}` 与 `offer`，界面如 `screenshots/01-server-auto-monitoring.png`（无确认框）
  - 发送 `via:"lan"`：服务端无响应并弹出「配对请求（局域网测试客户端/7369/127.0.0.1）」（`screenshots/02-server-lan-pair-prompt.png`）；xdotool 点击「确认」后才收到 `pair_ok / ice / offer`
- 多设备同时观看（Linux 联调，Xvfb :77 服务端 / :78 客户端 1 / :79 客户端 2）：
  - 两台客户端依次经局域网配对确认后，服务端显示「实时监控中 · 投屏 2 台 / 当前连接数 2 台设备」并列出两台设备（`screenshots/03-server-two-viewers.png`）
  - 客户端 1 实测投屏 `1280×800 · 27 fps · 0 ms · 直连`，客户端 2 同时投屏 `640×400 · 25 fps · 3 ms · 直连`，客户端 1 全程不断流；联调结束进程已全部清理
  - 服务端新增局域网配对确认队列 `_promptQueue`，并发请求逐个弹窗不丢失
- Linux 正式包：`et-mirror-{server,client}-1.2.1-linux-x64.tar.gz`（约 19.98/19.95 MB）与 `et-mirror-{server,client}_1.2.1_amd64.deb`（约 16.36/16.33 MB，`dpkg-deb` 校验 Version `1.2.1`、Architecture `amd64`、描述含「局域网 / 中继远程实时投屏」）
- Android 正式包：3 ABI × 2 角色 release 加固 APK 构建通过（`--split-per-abi --obfuscate`）；`aapt dump badging` 校验 6 个 APK 均为 versionName `1.2.1`，arm64-v8a versionCode `4006`、armeabi-v7a `3006`、x86_64 `6006`，包名 `com.et.etmirror.{server,client}`；体积：服务端 31.68/23.42/37.07 MB，客户端 32.01/23.80/37.40 MB（arm64/v7/x64）
- 中继（1.2.0 起，1.2.1 重建）：Linux 单文件 `--version`、`--help`、`:45699` 启动、`/health`、`/api/devices`（未鉴权 401 / 带 Key 200）实测通过；`packaging/relay/deploy_relay.sh` 通过 `bash -n`；TURN 凭证算法已用 RFC 5766 官方测试向量做单元测试
- Windows + 中继 CI：GitHub Actions `windows-latest` 运行 `53137582571` 成功（`build-windows` 与 `build-relay` 均成功）；NSIS 3.13（Unicode，x86-unicode）编译服务端/客户端安装包通过，PE 校验均为 Nullsoft Installer；服务端安装包 `RequestExecutionLevel=admin`、客户端安装包 `asInvoker`；便携包冒烟测试 `server smoke test: ALIVE`、`client smoke test: ALIVE`，中继 Windows exe `--version` 通过
- Windows 管理员权限：服务端可执行文件 `ETMirrorServer.exe` 启动时通过 `advapi32!CheckTokenMembership` 检测管理员令牌，未提权则调用 `shell32!ShellExecuteW("runas")` 以管理员身份重启自身并退出普通权限实例；便携包 PE 导入表确认 `SHELL32.dll` / `ADVAPI32.dll`；NSIS 服务端安装/卸载自动添加/清理 Windows 防火墙 TCP 45679 / UDP 45678
- Release 资产：`server-v1.2.1` / `client-v1.2.1` 各 8 项（Android 3 APK、Windows Setup EXE + portable ZIP、Linux tar.gz + deb、`{server,client}-SHA256SUMS.txt`），`relay-v1.2.1` 5 项（Linux/Windows 中继、deploy_relay.sh、README.md、relay-SHA256SUMS.txt）；`update.json` 中服务端/客户端/中继共 18 个下载链接全部 HTTP 200
- 验证边界：本云主机为 Linux，无 Windows 图形桌面与 Android 真机，因此 Windows 真实桌面捕获链路仅通过代码路径与 Linux Xvfb 同路径实测、CI 链接构建与进程存活冒烟验证，未在 Windows 真机点击验证画面；Android 端未真机点测扫码；NSIS 安装向导未在 Windows 上交互执行安装/卸载；强制 TURN 中转媒体未在公网 coturn 实例实测

### 1.1.2 及以前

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

### v1.2.3（2027-01-02）
- 新增实时声音传输：服务端捕获系统回环音频（Windows loopback / Linux PulseAudio monitor，无音频轨回退麦克风）并随屏幕流发送；客户端收到远端音频轨自动播放，支持静音与音量调节。
- 配对规则升级：取消服务端人工确认，输入正确 4 位配对码或扫码即直接连接；新增 32 位持久配对令牌，一次配对后双方持久保存，下次点击设备免输配对码直连。
- 手机播放页改版：隐藏顶部延迟/帧率统计，默认自动画质；按返回键呼出遥控器面板，可查看延迟与声音状态、切换画质、静音调音量、放大/还原与断开投屏。
- 中继增强：ET Relay 新增内置 STUN（--stun-port）与 /health stunActive；新增 Windows 管理员一键部署脚本 deploy_relay.ps1（自动安装 coturn、防火墙与开机任务）；新增 Android 手机中继端 App。
- 版本号 1.2.3（Android versionCode：arm64-v8a 4008 / armeabi-v7a 3008 / x86_64 6008）。

### v1.2.2（2027-01-01）
- 新增客户端画质切换（自动 / 4K 原画 / 1080P / 720P / 480P），按观看端独立重协商真实生效，多设备互不影响；首连即按所选档位编码，减少一次重协商。
- 播放页手机端自动横屏 + 沉浸式，双击 1×/2×、放大按钮、双指缩放（最高 4×）与拖动。
- 新增受信任设备免确认重连：首次配对成功后，下次输入当前配对码直接连接，无需服务端再次允许；扫码保持自动配对。
- 低延迟/流畅性优化：零缓冲播放、WARP 建连、旧连接回调身份校验；处理画质切换/多设备并发时的串帧与卡顿。
- ET Relay 中继端完善：内置 TLS（HTTPS/WSS）直连、`--check` 自检、一键部署脚本安装证书到 systemd、Windows/Linux 二进制与部署文档同步。
- 新增简洁官网下载站（GitHub Pages），同步全部下载方式与 1.2.2 版本；Linux 打包脚本修复 CMake 角色缓存问题。
- 版本号 1.2.2（Android versionCode：arm64-v8a 4007 / armeabi-v7a 3007 / x86_64 6007）。

### v1.2.1（2027-01-01）
- 新增：服务端 / 客户端设置页「连接中继器」配置弹窗（ID 服务器、中继服务器、API 服务器、Key；启用 UDP 打洞 / 启用 IPv6 P2P 连接 / 启用 WebRTC P2P 连接），确认后持久化并立即生效，支持清除配置回到纯局域网
- 新增：自部署 ET Relay 中继服务器（纯 Dart，双栈监听、`/health`、`/api/devices` 设备目录、`/ws` WebSocket 信令中继、`x-et-key` 鉴权、host 注册/重命名/踢旧连接、client 会话与离线通知、中继自动重连）；Linux 单文件二进制 + Windows exe（CI）；`deploy_relay.sh` 一键部署中继服务与 coturn STUN/TURN（临时凭证 HMAC-SHA1）
- 新增：服务端自动生成并持久化 9 位远程 ID，配置中继后客户端可通过设备目录跨网络发现并发起配对，配对确认显示真实来源 IP；客户端远程设备卡片带「远程」徽章、中继配置后自动轮询远程设备、播放页统计新增媒体路径（直连 / P2P 打洞 / 中继转发）
- 修复：中继建立连接时缺少 `role=client` 导致被中继拒绝；配对弹窗/手动配对弹窗关闭动画期间提前释放 `TextEditingController` 造成断言崩溃
- 变更：版本号 1.2.1（Android versionCode `4006/3006/6006`）；许可协议、README、更新清单、Windows CI 发布说明同步；默认仍不配置中继，仅支持局域网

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
