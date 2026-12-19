# SnowAir Mac 功能对照

对照基线为 [CM-idea/SnowAir 的 e90bfe7 提交](https://github.com/CM-idea/SnowAir/tree/e90bfe7)，主要参考 `Native/Src/Win`、`Native/Src/Tool`、`Native/Src/Export` 和简体中文界面资源。界面对照采用原仓库的[亮色](https://github.com/CM-idea/SnowAir/blob/e90bfe7/images/Bright.png)、[深色](https://github.com/CM-idea/SnowAir/blob/e90bfe7/images/dark.png)、[图片编辑](https://github.com/CM-idea/SnowAir/blob/e90bfe7/images/image-editor-v0.1.33.png)与[快捷翻译](https://github.com/CM-idea/SnowAir/blob/e90bfe7/images/quick-translate.png)截图。上游公开了 Lite 主程序，未包含定制 Ling 实现及专业版完整源码。下表列出 SnowAir Mac v0.0.1 的实现与差异。

| 原版模块 | Mac 上的入口和能力 | 差异及限制 |
| --- | --- | --- |
| WinCap、WinCapTrail | [截图](../Sources/Capture.swift)支持区域、全屏、窗口、前台窗口、延时、重复、取色、放大镜、参考线、排除应用和工具栏。选区可移动、拖动八个控制点调整，常用工具直接在选区内标注。回车进入完整编辑器并保留标注图层 | 一次选区限一台显示器。回溯需开启截图历史和「截图回溯」，按 ↑ ↓ 在同一显示器的同尺寸快照之间切换。可重新裁切和标注，旧标注图层不会还原。回溯最多十次，约 192 MB |
| CapLong、LongMatch | [长截图](../Sources/Scrolling.swift)匹配重叠行，可手动或自动向下滚动、暂停和继续 | 避开导航栏、动画、视频和重复图案。页面跳跃太远时向上滚回重叠区域 |
| AnnotHost、ImageEditAnnot | [标注](../Sources/Marks.swift)支持移动、矩形、椭圆、多边形、星形、箭头、线段、画笔、荧光笔、渐隐画笔、文字、序号、马赛克、模糊、包浆、高亮、反色、水印、遮挡、橡皮擦和裁剪 | 标注工具可拖动排序、隐藏或恢复。可设置尺寸、对齐、选区工具栏主题和编辑器字母键。包浆通过系统滤镜模拟，部分笔刷、复合样式和对象编辑行为有差异 |
| 演示画布 | [白板和屏幕标注](../Sources/Editor.swift)支持纯色新页、导入背景、快照、切页、全屏、录制、多页导出；透明标注层可切换鼠标穿透 | 白板切页后已有笔迹会合并进页面。PPT 背景按静态页面导入 |
| CapVideo、VideoMp4、VideoGif | [录制](../Sources/Movie.swift)支持框选后调整、单次声音设置、录制边框、分段暂停和继续、取消、控制浮窗、麦克风设备、系统音频、光标、点击效果、鼠标高亮、选区内标注、保存或复制文件。支持 MP4、GIF、APNG 和动态 WebP | MP4 上限 3840 × 2160、60 fps，动图最长边上限 1920、30 fps。若排除轻雪本身，实时标注也会被排除。未加入跟随镜头及全局键盘按键显示 |
| WinPin、ClipPin、PinMenu | [贴屏](../Sources/Pin.swift)支持选区、文字、文件、剪贴板、批量显隐、恢复、置顶、锁定、旋转、翻转、透明度、缩略、专注、编辑、穿透和边框 | 镜像可按位置选「屏幕镜像」，或选「窗口镜像」绑定具体窗口。右键可冻结。穿透会把点击交给贴图下方的窗口，不会向其他位置的镜像源转发 |
| OCR、WinQuickTranslate | [文字识别和翻译](../Sources/TextTools.swift)支持 Vision 多语言、条码和二维码识别、二维码生成、手动纠偏、竖排中文重排、译图对比、文本导出、词典、翻译历史侧栏、置顶、搜索语言与系统语言包 | 「校正与竖排」需框紧等距文字并指定行列。译图要求识别行和译文行能一一对应。采用 Apple 翻译，未接入原版多家在线服务、PP-OCR 或 Bergamot 插件 |
| WinClipboard、ClipTagWindow | [剪贴板与晾衣架](../Sources/Clipboard.swift)支持分类、标签、收藏、搜索、图片 OCR、合并文本、图文混合内容、单击或双击取用、单独复制图或文、可选连续或合并自动粘贴、拖放暂存、便签和悬停展开 | 图文识别依赖来源应用同时提供文字和 PNG 或 TIFF 数据，合并粘贴的效果取决于接收应用。文件按路径引用，移动或删除文件后原路径会失效 |
| ImageEditCollage、ImageEditMerge、PptxWriter | [拼图与文档](../Sources/Studio.swift)支持网格、横向、纵向、自由布局、分割、移动、锁定、裁切填充、边距与圆角、缩放预览、宽高互换与比例锁定、撤销与重做移动和尺寸调整、文档页面留白、原尺寸拼接、排序、批量导出和质量调整 | 单次文档导入和合成画布受约 6400 万像素预算限制。PPT 导入借助 Keynote，导出使用[移植的 C++ 写入器](../Native/PptxWriter.cpp)。文档会栅格化，部分嵌套拼图模板和图层操作未对齐 |
| WinSettingHistory | [历史记录](../Sources/Library.swift)支持截图、贴图、录像文件路径、收藏标签、保留天数和可选加密存档 | 使用本机钥匙串。回溯整屏和翻译历史仅在当前会话内可用。保存到磁盘的文件独立管理 |
| WinSetting、HotkeyHook | [偏好设置](../Sources/Preferences.swift)支持主题、菜单栏行为、登录启动、输出格式和命名、快捷键、配置导入导出、手动检查更新 | 目前仅有简体中文界面。配置文件不含本地历史、应用授权或登录项。未移植 Windows 便携模式、DLL 插件管理器和自动更新安装器 |
| 专业版公开介绍 | 「通用 → 超级动作」支持 Option 或 Control 配合左键、右键、中键调用轻雪工具、调整设备音量、打开指定应用。镜像见贴屏一栏 | 动作保留原始点击，部分音频设备不支持调节。没有实现亮度控制和专业版 AI 模型接入 |

## 验证方式

在仓库根目录执行 `./build.sh test`。测试覆盖坐标、长图接缝、图片与文档导出、拼图、标注、回溯缓存、加密往返和保留期限。图形会话中执行 `.build/tests --ui` 会额外渲染主要窗口，用专用剪贴板和合成图片验证图文顺序、选区内拖画、录制框颜色与透明度、工具栏状态、Vision 识别及二维码。

可用 FFmpeg 生成一秒的测试视频，执行视频合并和动图帧数检查。以下命令只写入构建目录，不抓取屏幕或麦克风。

```sh
mkdir -p .build/fixtures
ffmpeg -hide_banner -loglevel error -f lavfi -i 'testsrc=duration=1:size=320x180:rate=10' \
  -f lavfi -i 'sine=frequency=300:duration=1' -pix_fmt yuv420p -c:v libx264 \
  -c:a aac -n .build/fixtures/source.mp4
.build/tests --movie
```

实际屏幕权限、多显示器切换、动态窗口捕获、录音设备、辅助功能、登录项、钥匙串重启恢复、翻译语言包和 Keynote 自动化需要在相应的系统环境中单独验证。

### 实机录屏复核

在图形会话中运行 `.build/tests --overlay`，会短暂显示实际录制框和控制浮窗，检查窗口位置、排除列表、暂停、隐藏和关闭行为。该测试不启动录制，也不会读取桌面内容。以下步骤用于验证实际录制结果。

- 在主屏与副屏分别按 F2。拖选后移动选区、调整四角，确认开始前可以更改声音。录制时切换到其他应用，确认四边绿色、框内点击可操作应用。
- 切到画笔并标注，恢复指针穿透。暂停后检查橙色虚线，继续录制并隐藏浮窗。用 F2 停止，检查边框消失，成片只含选区和笔迹，没有边框或控制浮窗。
- 分别在全屏、贴边选区和开启排除应用时复测，确认暂停时段没有进入成片。用红叉取消一次，检查边框、画笔层和控制浮窗都已关闭。
