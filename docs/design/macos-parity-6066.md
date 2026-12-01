# Mac 功能对齐（6066，2026-12-01）

基线：GitHub `132368e`，对照当前移动端的可达界面与共享业务路径。未启动应用、自动操作界面或播放影片，以下为实现与构建结论。

## 本次补齐

| 模块 | Mac 处理 |
| --- | --- |
| 聚合媒体库 | 将原移动端 LibraryConfigPage 提取成 AggregateLibraryConfigurationView，两端直接共用。Mac 支持媒体库命名、电影/剧集/文件/待匹配数量、存储浏览、目录导入、文件源开关/扫描/停止/重命名/移除、存储重命名和移除。片源页保留原生分段与原生导航。 |
| 影视服务器 | 继续共用 ServerAddressDraft、LibraryStore 认证与更新路径；补齐 Plex PIN 账户授权、授权取消与关闭时的任务取消；无用户名的已有服务器显示令牌模式；卡片右键可刷新连接与数量，失败直接显示在卡片。 |
| 首页 | Mac 原生 ScrollView 分页，支持触控板、上一部/下一部、圆点选择及自动轮播。显示标题图、评分、发行日期、题材、三行简介、完整简介；优先 TMDB 无字海报。背景随当前海报取色，支持减少动态效果。 |
| 本地首页候选 | 从最近入库候选中选八部，同一资料一天内保留仍可用的候选，侧栏切换不重置。修正原先可能从收藏栏目取轮播内容的问题。 |
| 首页缓存与隔离 | Mac/TV 首页共用缓存加载器；刷新已有内容时保留原栏目直到新响应就绪。按服务器地址、账号、观看资料、语言地区隔离；复用 HomeStartupCache 磁盘快照，先显示旧内容，再重新读取服务器。手动刷新仍走现有服务器一致性同步。 |
| 继续观看 | Mac 使用同一 HomeContinuingCaption、进度与已播/总时长覆盖层，修正本地继续观看栏目未被识别为继续观看卡片的问题。 |
| 卡片操作 | Mac/TV 共用卡片右键观看标记、收藏及可下载条目的下载动作；实际操作仍经 LibraryStore，保留来源身份和服务器能力限制。 |
| 搜索 | NativeSearchModel 由根视图持有：提交才查询、历史、海报推荐、服务器分组、缓存结果切换范围。侧栏切换保留搜索词/结果；观看资料、服务器账号/地址、语言地区变化时清除旧上下文，取消的旧请求不能回写。没有结果时隐藏范围切换。 |
| 桌面交互 | 原生 SidebarCommands；Cmd+1 首页、Cmd+2 片源、Cmd+F 搜索、Cmd+R 刷新、Cmd+, 设置、Cmd+O 导入影片、Cmd+Shift+O 添加本地文件夹。默认窗口 1200×820。 |
| 播放键盘 | 明确将键盘焦点交给播放器；空格暂停/继续、方向键快进快退、Esc 关闭二级控件或退出。二级控件存在时不抢占空格/方向键，避免干扰字幕搜索和设置。 |
| 图标 | 共用移动端的图标选择资源，Mac 用 NSApplication.applicationIconImage 更新 Dock 图标并持久化选择。Finder 中的安装包图标保持默认，这是系统能力差异。 |
| 本机构建 | 新增 install-macos-local.sh。缺少有效开发身份时可本地 ad-hoc 签名，保留沙盒、文件选择和网络权限，仅从安装副本移除 iCloud 权限；工程原 entitlement 不变。CloudKit 入口先检查真实签名能力，避免无权限时调用默认容器。 |

## 继续共用的功能

电影/剧集详情、续播及选集、查看全部与批量操作、媒体信息、元数据匹配、下载、字幕与在线字幕、官方/自定义弹幕、双内核策略与切换、进度预览、片头片尾、Trakt、观看资料、缓存清理、主题与语言地区均沿用生产共享组件。本次没有为 Mac 再复制播放或媒体库业务后端。

## 平台差异与边界

- 手机亮度/音量/长按倍速手势、收缩底栏使用手机输入方式；Mac 使用侧栏、菜单与键盘。
- Top Shelf 属于 Apple TV 系统扩展，不在 Mac 伪造。播放窗口继续使用现有 Mac 呈现方式。
- MPV 的 macOS 渲染后端未更换；没有以功能对齐为由重写已使用的解码与色彩管线。
- 本地 ad-hoc 安装包没有 iCloud 权限，因此不能进行 CloudKit 跨设备同步。服务器同步、Trakt、局域网播放不依赖这项权限。使用有效开发签名及原 entitlement 构建时，云同步入口按实际签名能力启用。
- 不能从编译和离线检查推断实际播放、焦点/输入、画中画、字幕效果和功耗均已通过验证。

## 参考与验证

复用来源是本项目当前移动端共享组件，不复制第三方播放器代码。桌面交互采用 Apple 原生方案：

- [SwiftUI 菜单与 SidebarCommands](https://developer.apple.com/documentation/swiftui/building-and-customizing-the-menu-bar-with-swiftui)
- [签名信息字典](https://developer.apple.com/documentation/security/signing-information-dictionary-keys)
- [Mac Dock 图标接口](https://developer.apple.com/documentation/appkit/nsapplication/applicationiconimage)

检查：Mac、iOS Simulator arm64、tvOS arm64 Debug 构建；verify-native-home.py 覆盖分路加载、部分失败、取消、上下文隔离、磁盘恢复后重新查询；verify-native-search.py 覆盖提交式搜索、历史、电影/剧集筛选、本地可见性、侧栏/范围缓存及旧请求取消。安装脚本验证 bundle ID 与签名，不启动应用。

手动重点：新增/编辑每类服务器与存储，导入多目录和文件源开关；切换观看资料后首页/搜索内容隔离；触控板轮播与圆点；继续观看时长；Plex 浏览器授权；快捷键与字幕搜索输入；双向切换内核、字幕、弹幕、下载、画中画；Dock 图标与浅深色主题。
