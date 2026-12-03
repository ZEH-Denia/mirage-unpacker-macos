# Mirage Unpacker for macOS（PKD）

PKD 是一款从 Wallpaper Engine 场景壁纸包 `scene.pkg` 提取素材的 Mac 应用。它可以批量解包、把场景导出为静态图片，也能分离部分壁纸里的 X-Ray 图层。

[**下载最新版 DMG**][releases] · [快速上手](#快速上手) · [选哪种导出方式](#选哪种导出方式) · [从源码构建](#从源码构建)

[Mirage][mirage] 负责下载和播放壁纸。PKD 可以读取 Mirage 已下载的素材库，也可以直接打开本地壁纸包。手上已有壁纸包时，可以独立使用 PKD。

## 下载与安装

**系统要求**为 macOS 14 Sonoma 或更新版本。GitHub 发布的 DMG 适用于 Apple Silicon（M 系列）。Intel Mac 可[从源码构建](#从源码构建)。

1. 打开[最新版发布页][releases]，在 **Assets** 下载 `Mirage-Unpacker-for-macOS-<版本>.dmg`。
2. 双击 DMG，把 **PKD** 拖进 **Applications**，再从「应用程序」打开 PKD。

应用尚未经过 Apple 公证。若 macOS 阻止首次打开，请先确认安装包来自本仓库的发布页，再按 Apple 的说明前往「系统设置 › 隐私与安全性」，点击「仍要打开」。[Apple 支持](https://support.apple.com/zh-cn/102445)

安装后可从菜单栏选择「PKD › 检查更新…」。应用内更新失败时，可从 [GitHub Releases][releases] 手动下载最新版。

## 快速上手

1. **完成首次设置。** 阅读文件访问说明，点击「同意并继续」，确认素材库、输出目录和导出方式。完成后，PKD 会扫描素材库。已有设置会在升级时保留。
2. **打开壁纸。** 使用 Mirage 时，在素材库里选一张场景壁纸。已有本地文件时，把 `.pkg` 或包含壁纸包的文件夹拖进 PKD，也可按 `⌘O` 打开。临时导入项只保留到本次会话结束。
3. **解包或导出。** 选中壁纸后按 `⌘↩`，或点击工具栏右侧的解包按钮。按住 `⌘` 可多选，再一起加入队列。
4. **查看结果。** 在详情或「队列」中打开导出结果。图片可在 PKD 中预览，也可在 Finder 中定位。

## 选哪种导出方式

在「设置 › 导出模式」切换任务类型。两个输出目录均可修改，每张壁纸使用独立子文件夹。

| 你想要什么 | 选择 | 默认保存位置 |
| --- | --- | --- |
| 保留包内文件，例如纹理、模型和场景描述 | **完整解包** | `~/Pictures/MirageExtracted/` |
| 保存静态整图或单张素材 | **仅导出图片** | `~/Pictures/MirageImages/` |

「仅导出图片」会使用临时目录，完成后清理临时解包文件。使用「完整解包」时，也能从场景详情或完成任务的队列结果单独导出图片。

### 整图、散件和 X-Ray

在「设置 › 导出模式 › 场景导出内容」选择要保存的图片。

| 选项 | 保存内容 |
| --- | --- |
| **只导出整图** | 保存一张以壁纸标题命名的静态画面。可直接导出的单层原图保留格式，拼接结果保存为 PNG。 |
| **只导出散件** | 保存可提取的独立图片素材，例如背景和角色贴图。支持从部分动画纹理导出 GIF。 |
| **两种都导出（默认）** | 同时保存整图和散件。无法拼出整图时，仍可导出可用的散件。 |

**X-Ray** 是某些壁纸里随鼠标位置显示另一张图的效果。PKD 识别到对应纹理后，会在导出散件时优先保存「正常」和「X-Ray」两张图。

**整图是静态画面。** 拼接图长边最多 4096 像素，时钟、粒子等动态效果会省略。整图无法拼接时，队列会显示原因。再次导出同名图片时，可在「重复图片」中选择保留两份、跳过已有图片或覆盖。

## 常见问题

**素材库为什么是空的？** 确认 Mirage 已下载带 `scene.pkg` 的场景壁纸。默认扫描 `~/Library/Application Support/Mirage/Workshop/content/431960/`。如果素材在其他位置，到「设置 › 路径 › 素材库」手动选择包含各壁纸子文件夹的目录，再按 `⌘R` 刷新。只有一个壁纸包时，用 `⌘O` 直接打开即可。

**为什么导不出视频或网页壁纸？** PKD 的输入是场景壁纸包。Mirage 可播放视频和网页壁纸。[Mirage 文档](https://mirage.simplehac.cn)

**怎么释放磁盘空间？** 打开侧栏「存储」查看解包产物与导出图片的占用。勾选后点「移到废纸篓」。缺少新版归属记录的旧产物可用「查看并清理旧产物…」逐项检查。PKD 以只读方式打开原始壁纸文件，清理针对 PKD 的输出与临时文件。

**任务失败时去哪看原因？** 打开「队列」查看结果，或切到右侧「日志」。完整日志保存在 `~/Library/Logs/PKD/`。反馈问题时，请附上 PKD 版本、macOS 版本和相关日志。[提交 Issue](https://github.com/ZEH-Denia/mirage-unpacker-macos/issues)

## 从源码构建

构建需要含 Swift 6 的 Apple Command Line Tools，以及编译 [RePKG][repkg] 所需的 .NET 8 SDK。使用 DMG 安装时，应用已内置 RePKG。

```bash
git clone https://github.com/ZEH-Denia/mirage-unpacker-macos.git
cd mirage-unpacker-macos

./tools/build-repkg.sh  # Apple Silicon。Intel Mac 改用 ./tools/build-repkg.sh osx-x64
(cd app && swift package resolve --disable-sandbox)
(cd app && ./scripts/make-app.sh)
```

构建产物位于 `app/dist/PKD.app`。`app/Sources/PKDApp/` 包含 SwiftUI 界面，`app/Sources/PKDKit/` 包含素材库、解包和队列逻辑。RePKG 的 macOS 兼容及原子写入补丁位于 `tools/`，由构建脚本应用。

<details>
<summary>回归验证与发布流程</summary>

在仓库根目录运行 `bash app/scripts/verify.sh`。加 `--with-matrix` 可追加真实场景验证，需要本机素材库与 Mirage。退出码 `3` 表示有必需项未验证，`--with-real-baseline` 可把历史真实包比对列为验收项。

- [合成测试基线与覆盖范围](docs/REPRODUCIBLE-BASELINE.md)
- [场景静态组合验证](docs/SCENE-RENDERING-VALIDATION.md)
- [存储清理与数据保护](docs/DATA-SAFETY-VALIDATION.md)
- [应用内更新验证](docs/UPDATE-FAILURE-VALIDATION.md)

发布时先更新 `VERSION`，再在装有 Sparkle 签名私钥的 Mac 上运行以下命令。

```bash
release_version=$(cat VERSION)
(cd app && PKD_VERSION="$release_version" PKD_BUILD="$release_version" ./scripts/make-app.sh)
(cd app && ./scripts/package-release.sh "$release_version")
(cd app && ./scripts/generate-appcast.sh "$release_version" "v$release_version")
```

先上传 DMG 到对应 GitHub Release，再提交 `updates/appcast.xml`。GitHub Actions 会把签名后的更新源部署到 GitHub Pages。Sparkle 私钥保存在发布者的登录钥匙串中。

</details>

## 许可

项目代码采用 [MIT 许可](LICENSE)。RePKG 与其他依赖的许可见[第三方声明](THIRD-PARTY-NOTICES.md)。使用导出的素材时，请遵守原作者的许可。

[releases]: https://github.com/ZEH-Denia/mirage-unpacker-macos/releases/latest
[mirage]: https://github.com/laobamac/MirageWallpaper
[repkg]: https://github.com/notscuffed/repkg
