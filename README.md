# 星露谷NW (Stardew NW)

面向中文玩家的《星露谷物语》（Stardew Valley）Nexus Mods 跨平台客户端（支持 **Android** 与 **Windows**），纯本地运行、零后端依赖。

## 核心特性

- **多维浏览与中文大类归拢**：基于 Nexus Mods v2 GraphQL 实时拉取星露谷全站 3.7 万+ MOD，将原有 26 个英文细碎分类归拢为 7 大中文分类（扩展与剧情、画面与美化、人物与肖像、实用与玩法、农场与物产、前置与工具、其他综合），支持按热门赞赏、最多下载、最近更新、最新发布、经典老模组排序。
- **精准搜索**：支持输入纯数字 MOD 编号（如 `1915`）或 N 网链接直接定位详情页，也支持中文自动转英文关键词检索。
- **SMAPI 1.6 兼容性标签**：内置对接 `Pathoschild/SmapiCompatibilityList` 官方兼容性数据库（自动本地缓存），为每个 MOD 标注「1.6 兼容 / 需非官方版 / 需手动处理 / 已失效」状态，支持一键筛选仅看 1.6 兼容。
- **零配置即时中文翻译 + 结构化简报**：无需任何 API Key，打开即自动将英文标题、一句话简介、提炼要点及完整长文即时翻译为中文并本地缓存，同时完整保留原版长文与预览图切换查看。
- **前置依赖一键跳转**：高亮列出必装前置 MOD，站内前置点击即可在应用内直接跳转。
- **双模式下载与双端安装适配**：
  - **免费账号模式**：点击下载自动精准打开对应文件的 N 网下载页。
  - **Premium 会员模式**：配置个人 API Key 后支持软件内极速直连流式下载。
  - **Windows 端**：支持自动检测 Steam / GOG 游戏 `Mods` 目录，下载后一键解压安装。
  - **Android 端**：适配 SMAPI 手机版（1.6，如 NRTnarathip 的 SMAPI Launcher），支持将 `.zip` 包一键分享交给 SMAPI Launcher 导入，或解压到授权目录。

## 开发与构建

```bash
# 安装依赖
flutter pub get

# 静态检查与单元测试
flutter analyze
flutter test

# 构建 Android APK
flutter build apk --release

# 构建 Windows 桌面端（需安装 Visual Studio Desktop C++ 工作负载）
flutter build windows --release
```
