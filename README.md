<div align="center">

# 🌱 星露谷NW (StardewNW)

**面向中文玩家的《星露谷物语》Nexus Mods 跨平台客户端**

找 MOD · 看中文简报 · 查 1.6 兼容 · 一键下载 · 直装 SMAPI，一站搞定

<p>
  <a href="https://github.com/KK-TN/StardewNW/releases">
    <img src="https://img.shields.io/github/v/release/KK-TN/StardewNW?style=flat-square&color=2e7d32&label=最新版本" alt="Release" />
  </a>
  <a href="https://github.com/KK-TN/StardewNW/actions/workflows/build.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/KK-TN/StardewNW/build.yml?style=flat-square&label=云端构建" alt="Build Status" />
  </a>
  <a href="https://github.com/KK-TN/StardewNW/releases">
    <img src="https://img.shields.io/github/downloads/KK-TN/StardewNW/total?style=flat-square&color=d9822b&label=总下载量" alt="Downloads" />
  </a>
  <img src="https://img.shields.io/badge/Platform-Android%20%7C%20Windows-4caf50?style=flat-square" alt="Platform" />
  <img src="https://img.shields.io/badge/Flutter-3.x-02569B?style=flat-square&logo=flutter" alt="Flutter" />
  <a href="https://github.com/KK-TN/StardewNW/blob/main/LICENSE">
    <img src="https://img.shields.io/github/license/KK-TN/StardewNW?style=flat-square&label=协议" alt="License" />
  </a>
</p>

[快速下载](#-快速下载与安装) · [核心特性](#-核心特性) · [安卓 SMAPI 适配](#-android-手机端适配-smapi-手机版-16) · [常见问题](#-常见问题-faq) · [赞助支持](#-赞助与打赏)

</div>

---

## ✨ 为什么做「星露谷NW」？

《星露谷物语》（Stardew Valley）绝大多数优质 MOD 都集中在 Nexus Mods（N 网），但对于中文玩家而言，原版网页广告杂乱、全英文长文晦涩难懂、30 多个分类过于零碎、找前置与查 1.6 兼容性耗时费力，手机端安装进 SMAPI 更是一步一个权限坑。

**星露谷NW** 是一款**纯本地、零后端、开源免费**的跨平台客户端，专门针对星露谷 MOD 生态深度打磨：

| 痛点场景 | N 网原版网页 | 🌱 星露谷NW |
| :--- | :--- | :--- |
| **英文简介与长文** | 数千字全英文 + 杂乱 BBCode | **零配置自动即时翻译**，并发提速并本地缓存，保留可点击展开的折叠面板与代码块 |
| **1.6 兼容性排查** | 需手动去 `smapi.io` 逐个查 | **内置同步 SMAPI 官方兼容数据库**，卡片直接标出 🟢1.6兼容 / 🟠需非官方版 / 🔴已失效 |
| **分类与精准查找** | 26 个英文细碎分类、不支持中文搜 | 归拢为 **7 大中文分类**，支持 **编号直达（如 `1915`）**、链接直达、**中文自动转英文检索** |
| **前置依赖** | 嵌套多层网页来回跳 | 独立「前置」选项卡，**点击直接在软件内跳转详情** |
| **下载与装入游戏** | 手动找压缩包、手动解压、容易套娃报错 | **内置下载队列 + 自动剥壳识别 `manifest.json`**；Windows 一键解压，Android 借 **Shizuku** 直装入 SMAPI |

---

## 🚀 核心特性

### 1. 实时同步全站 3.7 万+ 星露谷 MOD
- 直连 Nexus Mods v2 GraphQL 接口，作者刚发布的新 MOD 实时可见。
- 将原始 26 个英文分类归拢为 **7 大中文分类**：`扩展与剧情`、`画面与美化`、`人物与肖像`、`实用与玩法`、`农场与物产`、`前置与工具`、`其他综合`。
- 支持 **热门赞赏 / 最多下载 / 最近更新 / 最新发布 / 经典老模组** 5 种排序，支持在「设置」中通过 18+ 年龄确认解锁全站内容。

### 2. 零配置即时中文翻译 + 结构化排版
- **开箱即用**：无需申请任何翻译或大模型 API Key，打开自动并发翻译标题、简报、详情长文及文件列表版本说明，并落盘缓存。
- **防乱翻保护**：自动识别 JSON 配置、代码块与 `true/false` 键值原样等宽展示，杜绝把配置项乱翻成“默认=假”。
- **真实折叠面板**：完整还原 N 网 `[spoiler]` 折叠块，支持一键切换「中文 / 原文」对照阅读。

### 3. 本地模组管理（找 → 下 → 装 → 管闭环）
- 自动扫描游戏 `Mods` 目录并解析 `manifest.json`，清晰展示模组名称、版本、作者与简介。
- 支持本地搜索、全部 / 已启用 / 已禁用筛选、**一键启停**（兼容 SMAPI `.` 规则）、单个卸载与**一键清空**。
- **智能剥壳安装器**：完全对齐 SMAPI 官方安装逻辑，解压时自动递归寻找 `manifest.json`，自动剥离多余外层空壳目录、散包自动建文件夹，兼容多 MOD 合集压缩包。

### 4. 双端响应式界面与个人中心
- **Windows 宽屏**自动采用左侧导航栏 + 多列宫格；**Android 手机**自动切换底部 3 栏导航 + 紧凑双列宫格，支持浅色羊皮纸与深色护眼主题。
- **「我的」个人中心**聚合：N 网账号登录、收藏清单、全局下载管理（正在下载 / 已完成 / 失败重试）、浏览历史与独立「设置」页（代理、缓存与目录管理）。

---

## 📦 快速下载与安装

请前往本项目的 **[Releases 发布页](https://github.com/KK-TN/StardewNW/releases)** 下载对应平台的最新版安装包：

### 🖥️ Windows 桌面端（Windows 10 / 11 x64）
1. 下载 `StardewNW-Windows-x64.zip` 绿色压缩包。
2. **将压缩包完整解压**到任意文件夹（已内置基础 VC++ 运行库，免安装环境）。
3. 双击 `stardew_nw.exe` 即可直接运行。
4. 进入「本地模组」点击 **「自动检测 Steam/GOG 目录」**（或手动绑定你的游戏 `Mods` 文件夹），即可管理已装模组并在下载后一键解压安装。

> **提示**：由于个人开源软件未购买商业代码签名证书，首次双击时 Windows SmartScreen 可能会弹出蓝框提示“Windows 已保护你的电脑”，点击 **「更多信息」→「仍要运行」** 即可。

### 📱 Android 手机端（适配 SMAPI 手机版 1.6）
1. 下载 `StardewNW-Android.apk` 并安装到手机。
2. **直接管理 `Android/data` 与一键装入 SMAPI（推荐）**：
   - 在 Android 14 / 15 上，系统默认封锁普通应用访问 `Android/data/abc.smapi.gameloader/files/Mods`。
   - **星露谷NW** 集成了与 MT 管理器 / ZArchiver 同款的开源 **[Shizuku](https://shizuku.rikka.app/zh-hans/)** 通道（**无需 Root**）：
     1. 安装 Shizuku 并通过手机自带「开发者选项 → 无线调试」启动；
     2. 打开星露谷NW → 切换到「本地模组」→ 点击 **「一键授予 Shizuku 权限」**；
     3. 授权成功后即可直接扫描、启停、清空 SMAPI 手机版内的所有 MOD，并在下载完成后点击 **「一键装入 SMAPI」** 静默解压直装进游戏！
   - 若暂不使用 Shizuku，下载完成后也可直接点击按钮分享 `.zip` 给 SMAPI Launcher 手动导入。

---

## ❓ 常见问题 FAQ

<details>
<summary><b>1. 提示「无法连接到 Nexus Mods」怎么办？</b></summary>

Nexus Mods 服务器位于海外，国内直连偶尔会超时或连接重置。请先开启加速器或代理后重试；如果你的代理软件仅开了本地端口（非 TUN 全局模式），请进入 **「我的 → 设置 → 网络与代理设置」**，开启自定义 HTTP 代理并填入本地地址与端口（如 `127.0.0.1:7890`）。

</details>

<details>
<summary><b>2. 为什么下载免费账号 MOD 时偶尔会弹出验证窗？</b></summary>

Nexus Mods 对免费账号启用了 Cloudflare 安全风控。星露谷NW 会优先复用你已登录的同内核 WebView 会话在后台直接获取下载链接；仅当尚未登录或 N 网服务器强制要求人工完成真人验证时，才会弹出底部小窗交由你本人完成验证（本软件严格遵守合规规范，绝不绕过人机验证）。如果是 Nexus Premium 付费会员，在「我的」中绑定 API Key 即可全程无弹窗高速直连。

</details>

<details>
<summary><b>3. 为什么找不到某些标记为 18+ 的星露谷 MOD？</b></summary>

为避免误触，软件默认隐藏 N 网标记为 `Adult Content` 的内容。年满 18 周岁的用户可前往 **「我的 → 设置 → 显示成人限制内容」** 通过年龄确认后开启，即可浏览星露谷全站全部 MOD。

</details>

---

## 🛠️ 项目结构与自行编译

### 目录架构
```text
StardewNW/
├── lib/
│   ├── main.dart                         # 应用入口与全局主题/缩放配置
│   ├── models/mod_models.dart            # MOD、分类映射、兼容状态、下载任务模型
│   ├── services/
│   │   ├── nexus_api_service.dart        # Nexus Mods v2 GraphQL 与直链/校验接口
│   │   ├── smapi_compat_service.dart     # SMAPI 1.6 官方兼容性 JSONC 同步与缓存
│   │   ├── translation_service.dart      # 零配置并发翻译引擎（防乱翻 + 本地缓存）
│   │   ├── download_manager_service.dart # 全局后台下载队列、进度管理与失败重试
│   │   ├── mod_installer_service.dart    # Windows/Android 智能剥壳解压与安装
│   │   ├── android_storage_service.dart  # Android 原生 Shizuku / 存储 MethodChannel
│   │   └── settings_service.dart         # 本地偏好、账号、收藏夹、历史记录持久化
│   ├── utils/bbcode_parser.dart          # 结构化 BBCode 解析器（折叠块/代码块/标题）
│   └── ui/                               # 自适应双端 UI 页面与组件
├── android/app/src/main/
│   ├── aidl/.../ISmapiFileService.aidl   # Shizuku 跨进程文件服务接口
│   └── kotlin/.../SmapiFileService.kt    # Shizuku UID 2000 穿透读写、剥壳解压与赋权
└── .github/workflows/build.yml           # GitHub Actions 双端自动编译与发布工作流
```

### 本地开发与自行编译
环境要求：Flutter 3.x（Dart 3.x）、Android SDK（编 APK）或 Visual Studio C++ 桌面开发工具（编 Windows EXE）。

```bash
# 1. 克隆项目并安装依赖
git clone https://github.com/KK-TN/StardewNW.git
cd StardewNW
flutter pub get

# 2. 静态检查与单元测试
flutter analyze
flutter test

# 3. 编译 Android APK
flutter build apk --release

# 4. 编译 Windows 桌面端
flutter build windows --release
```

---

## 🙏 致谢与免责声明

- 数据接口与模组资源版权归 **[Nexus Mods](https://www.nexusmods.com/stardewvalley)** 及各 MOD 原作者所有，本客户端仅作为第三方浏览与辅助管理工具，不托管、不二次分发任何 MOD 文件。
- 兼容性数据源自 Pathoschild 维护的 **[SmapiCompatibilityList](https://github.com/Pathoschild/SmapiCompatibilityList)**。
- Android 手机版适配参考了 **[NRTnarathip/SMAPI-Android-Launcher](https://github.com/NRTnarathip/SMAPI-Android-Launcher)** 的官方目录与安装规范，免 Root 目录读写依托开源项目 **[Shizuku](https://github.com/RikkaApps/Shizuku)**。

## 🍺 赞助与打赏

**星露谷NW** 坚持永久开源免费、零广告、零后端收费。如果这个工具帮你在星露谷找 MOD、装 MOD 省下了大量时间和精力，欢迎点右上角 **Star ⭐** 支持一下，或者请开发者喝杯星之果实酒吧的啤酒 🍺！

<div align="center">
  <table>
    <tr>
      <td align="center" width="260">
        <img src="docs/sponsor/wechat.jpg" width="220" alt="微信赞赏码" /><br />
        <b>💚 微信赞赏</b>
      </td>
      <td align="center" width="260">
        <img src="docs/sponsor/alipay.jpg" width="220" alt="支付宝收款码" /><br />
        <b>💙 支付宝打赏</b>
      </td>
    </tr>
  </table>
  <p><i>每一份支持都是持续维护与适配新版星露谷的最大动力，感谢各位农场主！🌱</i></p>
</div>

---

## 📄 开源协议

本项目基于 **[MIT License](LICENSE)** 开源，欢迎提交 Issue 与 Pull Request 共同完善！
