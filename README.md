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
3. **选择导出内容。** 从窗口右上角「导出」旁的下拉菜单选择「只导出一张整图」或「导出全部散件和一张整图」，点主按钮或按 `⌘↩`。按住 `⌘` 可多选。PKD 会记住上次选择，每张壁纸单独处理。搜索、导出状态和 X-Ray 筛选后，只导出可见选中项；隐藏的勾选会保留。按钮显示此次实际导出数量。
4. **查看结果。** 选中壁纸后点「详情」，或到「队列」查看结果。图片可在 PKD 中预览，也可用「打开保存文件夹」在 Finder 中查看。

## 操作提示

- 单击选中，双击或按空格预览，按 `⌘↩` 导出。点工具栏的「多选」，再单击壁纸即可勾选或取消。多选模式下双击不会导出。重复提交相同来源、目标和设置的未完成任务会被拦截。
- 网格中将鼠标移到壁纸上，右下角可按当前模式单独导出这一张，不改变已有选择。多选时快捷按钮隐藏。右键点击已选壁纸，可按菜单标明的数量批量导出。
- 点「视图」切换网格或列表、调整缩略图大小。点「排序与筛选」（较窄窗口中为「筛选」）查看已导出、未导出或 X-Ray 壁纸。点「导入」打开本地壁纸包，在边栏「位置」按目录浏览。
- 双击或按空格进入大图，左右方向键翻页，按 Esc 返回。顶部可缩放、适应窗口或检查 1:1 像素。大图右上角的「导出」只处理当前壁纸。
- 在「设置 › 常规」更改导出内容、保存目录和同名处理。「外观」管理缩略图、外观和动效，「高级」管理合成画质及诊断。新安装默认不弹出 Finder，也可以开启整批完成后显示。
- 「查看图片」默认适应窗口。用「原图 1:1」检查原始文件像素。静态整图会显示为完成；缺件和失败才进入「需处理」。未完成的同一批次不会反复打开 Finder。

## 两种导出方式

| 选项 | 每张壁纸保存的文件 |
|---|---|
| **只导出一张整图** | 只保存一张完整静态壁纸。无法生成整图时会提示原因。 |
| **导出全部散件和一张整图** | 保存一张整图和全部可提取的图片素材，包括普通图层、遮罩和 X-Ray 层。单张原图可以直接用作整图时，分别保留整图与原件。若无法合成，仍会保存可用散件并明确说明缺少整图。 |

首次使用默认只导出整图。旧版的「只导出散件」会迁移到第二项。新任务不应用旧版的尺寸筛选、最大图限制或批内去重。过去的导出目录与历史不变。中断任务恢复时沿用原任务的设置。

图片统一保存在「设置 › 图片保存位置」，默认为 `~/Pictures/MirageImages/`。每张壁纸使用独立子文件夹。临时解包文件会在任务完成后清理。需要原始 TEX、模型或场景描述时，可在包预览的「原始文件」中勾选保存。

**X-Ray** 是某些壁纸里随鼠标位置显示另一张图的效果。PKD 识别到对应纹理后，会在导出散件时优先保存「正常」和「X-Ray」两张图。

**整图是静态画面。** 默认高质量合成的长边最多 4096 像素。时钟、粒子等动态效果会省略。可在队列查看实际分辨率、已组合图层、忽略效果和无法还原的内容。再次导出同名图片时，可在「同名图片」中选择保留两份、跳过已有图片或覆盖。

## 2.1 静态场景

- **比较合成效果**。预览包内容时可并排查看壁纸自带预览和合成图，导出队列也会显示对比提示。预览可能是海报、方形裁切或动画的不同帧。色差属于检查线索，不用于自动替换原图或判定失败。
- **静态画面修复**。默认识别部分透明渐变中的重复缺色块、钳位边缘的视差露底，以及依赖播放器状态的空白控件。可在「合成画质」关闭「静态画面修复」。始终保留包内原始纹理，不对散件改色。
- **分块和分层**。有布局时按坐标、锚点、父级变换和网格绘制。缺少布局时仅对 2–64 张等尺寸、不透明、可唯一匹配的连续图块尝试自动拼图。若缺块、接缝含糊或存在辅助图层，请使用「导出全部散件和一张整图」保留可用素材。
- **支持范围**。增强了静态混合、明确声明的遮罩、独立骨骼动画轨道和纹理图集。能对部分场景引用的本地视频和动画纹理取首帧；部分平移材质和声明式首个图集可还原初始状态。不会执行包内脚本，不会重建实时频谱、时钟、交互或全部特效。查看队列报告确认适用范围。

## 工作流程

- **等待整图时**，有自带预览的壁纸会先显示封面，并在标题下标明来源。合成完成后再换成全尺寸图，分享与 1:1 使用实际图片。对于含大量备用动画的场景，静态预览和只导整图会优先解码布局所需图层。打开包内文件或导出全部散件时仍解码完整动画。最近合成的整图只在内存中短暂复用，文件变化或画质设置不匹配时重新处理。应用进入后台后会释放闲置缓存。
- **只想保存几张图**时，选中一张壁纸，按 ⌥⌘P，再点信息按钮中的「浏览包内文件…」。PKD 在临时目录解码，不会自动写入导出文件夹。查看缩略图、尺寸、格式、GIF 或场景预览，在「图片」和「原始文件」中分别勾选。点「保存所选文件…」后选择一个文件夹。结果保留包内目录，选中的 TEX 原件不会转换。保存后可直接打开结果。关闭预览会释放缓存。
- **查看 X-Ray** 时，打开可配对的壁纸包预览，点「对比 X-Ray」。可拖动分界线、用鼠标移动或固定圆形区域、调整叠加透明度，分别保存两张原图或当前合成 PNG。动画只取静态首帧合成。并非所有 X-Ray 效果都有可匹配的两张图。
- **设置导出质量**时，在「设置 › 高级 › 合成画质」中选择，也可从「文件 › 合成画质…」调整。快速预览长边最多 1600 像素。默认高质量模式保留可直接导出的单层原图。原始分辨率按画布 1:1 合成，大图分带写入 PNG，单边上限 16384 像素，总计不超过 134000000 像素，单张源纹理仍受 8192 像素边长限制。超限会明确报错。
- **暂停队列**会停止调度新任务，当前任务继续收尾。重新启动后可在队列中确认恢复中断任务，已完成任务不会重新执行。恢复以任务为单位，正在处理的包要重新读取。离线或已更改的素材需先检查原路径。对于可恢复的引擎中断，自动重试最多一次。
- **管理素材库**可添加 Mirage、Steam 创意工坊、本地目录和外置卷。主库可在管理窗口直接更换，附加位置支持直接放置的 PKG 或一层壁纸子目录。可以一起搜索和收藏，也可按来源浏览。点「检查重复壁纸」会对等大小的候选包逐个比较内容，结果供查看，不删除文件。旧版历史和收藏缺少来源信息，升级时按原先选中的主库迁移一次。

## 常见问题

**素材库为什么是空的？** 确认 Mirage 已下载带 `scene.pkg` 的场景壁纸。如果素材在其他位置，到「设置 › 常规 › 素材库 › 管理…」选择保存壁纸的文件夹。只有一个壁纸包时，点「打开壁纸包…」即可。

**为什么导不出视频或网页壁纸？** PKD 的输入是场景壁纸包。Mirage 可播放视频和网页壁纸。[Mirage 文档](https://mirage.simplehac.cn)

**怎么释放磁盘空间？** 打开侧栏「存储」查看解包产物与导出图片的占用。勾选后点「移到废纸篓」。缺少新版归属记录的旧产物可用「查看并清理旧产物…」逐项检查。PKD 以只读方式打开原始壁纸文件，清理针对 PKD 的输出与临时文件。

**任务失败怎么办？** 打开「队列」查看结果并重试。需要反馈时，从「帮助」菜单打开诊断日志文件夹，附上相关日志、PKD 和 macOS 版本。[提交 Issue](https://github.com/ZEH-Denia/mirage-unpacker-macos/issues)

## 从源码构建

从源码构建需要含 macOS 26 SDK 和 Swift 6 的 Apple Command Line Tools 或 Xcode、.NET 8 SDK、Python 3、ripgrep（`rg`）。[RePKG][repkg] 固定在提交 `8005eb2`，脚本不会自动切换已有的源码目录。使用 DMG 安装时，应用已内置 RePKG。

```bash
git clone https://github.com/ZEH-Denia/mirage-unpacker-macos.git
cd mirage-unpacker-macos

./tools/build-repkg.sh  # Apple Silicon。Intel Mac 改用 ./tools/build-repkg.sh osx-x64
(cd app && swift package resolve --disable-sandbox)
(cd app && ./scripts/make-app.sh)
```

构建产物位于 `app/dist/PKD.app`。`app/Sources/PKDApp/` 包含 SwiftUI 界面，`app/Sources/PKDKit/` 包含素材库、解包和队列逻辑。RePKG 的 macOS 兼容、原子写入、静态帧和流式动画编码补丁位于 `tools/`，由构建脚本应用。

<details>
<summary>回归验证与发布流程</summary>

在 Python 3.10 或更新版本的虚拟环境安装 Pillow，在仓库根目录运行 `bash app/scripts/verify.sh`。构建应用后运行 `bash tools/dev/native-ui-tests.sh`，通过隔离的 SwiftUI 离屏窗口和 RePKG 检查布局、选择、预览、设置和两种导出。为 `verify.sh` 加 `--with-matrix` 可追加真实场景验证，需要 NumPy、FFmpeg、本机素材库与 Mirage。首次运行会生成独立证据目录，未提供基线时只采集并报告画质未验证。将人工审阅通过的 `matrix.json` 保存在构建目录外，后续使用 `PKD_MATRIX_BASELINE=/path/to/matrix.json bash app/scripts/verify.sh --with-matrix` 检查相同素材的尺寸、平均绝对误差和误差超过 16、64 的像素占比，三项均以越低越好。退出码 `3` 表示有必需项未验证，`--with-real-baseline` 可把历史真实包比对列为验收项。

- [合成测试基线与覆盖范围](docs/REPRODUCIBLE-BASELINE.md)
- [场景静态组合验证](docs/SCENE-RENDERING-VALIDATION.md)
- [存储清理与数据保护](docs/DATA-SAFETY-VALIDATION.md)
- [应用内更新验证](docs/UPDATE-FAILURE-VALIDATION.md)

### 推送与发布前的隐私检查

首次克隆后，在仓库根目录执行 `python3 scripts/privacy/guard.py setup`，为当前仓库启用推送钩子并准备固定版本的 Gitleaks。推送前会检查即将提交的 Git 内容。GitHub Actions 也在每次分支推送、拉取请求和手动触发时检查。新截图、动图和视频需人工逐帧或分段复核，确认没有账号、通知或个人目录。要复核当前文件及清理基线之后的提交，可执行 `python3 scripts/privacy/guard.py git --head "$(git rev-parse HEAD)"`。

准备新版本时先更新 `VERSION`，在 Mac 上构建并打包。打包脚本会验证代码签名、生成 SHA-256 校验文件，再扫描只读挂载的最终 DMG。检查失败时会保留上一次通过检查的产物，请先处理失败原因，避免误传旧包。

```bash
release_version=$(cat VERSION)
tag="v$release_version"
name="Mirage-Unpacker-for-macOS-$release_version.dmg"
(cd app && PKD_VERSION="$release_version" PKD_BUILD="$release_version" ./scripts/make-app.sh &&
 ./scripts/package-release.sh "$release_version")
```

本地构建默认使用临时签名。需要进行 Apple 公证时，在已获发布授权的环境中为上述两步导出 `PKD_SIGN_IDENTITY`（Developer ID Application）和 `PKD_NOTARY_PROFILE`（已保存到钥匙串的 notarytool 配置名）。打包脚本会签名并提交 DMG，等待公证、装订与验证，最后生成摘要。代码仓库和日志中不得保存凭据。未配置时不会提交。构建或校验失败必须停止，不能使用 dist 中的旧包。

获得发布授权后，把 `app/dist/` 下本次生成的 DMG 和同名 `.dmg.sha256` 文件一起上传至对应版本的 GitHub Release 草稿。使用已登录的 GitHub CLI 将草稿中的两个文件下载到空目录，并用本地构建时保存的校验值核对。任一步失败就停止发布，重新构建并复核。

```bash
(
  set -eu
  check_dir=$(mktemp -d)
  trap 'rm -rf "$check_dir"' EXIT
  gh release download "$tag" --pattern "$name" --pattern "$name.sha256" --dir "$check_dir"
  cmp "app/dist/$name.sha256" "$check_dir/$name.sha256"
  python3 scripts/privacy/guard.py dmg "$check_dir/$name" --sha256-file "app/dist/$name.sha256"
)
```

确认草稿核验通过后，在保存 Sparkle 私钥的 Mac 上运行 `(cd app && ./scripts/generate-appcast.sh "$release_version" "$tag")`。脚本会对待签名副本再次检查内容和摘要，并验证更新源与 DMG 的签名。公开发布后，确认正式下载地址可用、下载文件与本地 SHA-256 一致，再提交 `updates/appcast.xml` 部署到 GitHub Pages。已发布版本的安装包不能原地替换，修订后应使用新版本。

</details>

## 许可

项目代码采用 [MIT 许可](LICENSE)。RePKG 与其他依赖的许可见[第三方声明](THIRD-PARTY-NOTICES.md)。使用导出的素材时，请遵守原作者的许可。

[releases]: https://github.com/ZEH-Denia/mirage-unpacker-macos/releases/latest
[mirage]: https://github.com/laobamac/MirageWallpaper
[repkg]: https://github.com/notscuffed/repkg
