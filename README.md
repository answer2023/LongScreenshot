# 一图到底

iPhone 上的长截图 App：往下滑，自动接成一张长图。全部在本机处理，App 自身不联网，不收集数据。

*A long-screenshot app for iPhone. Scroll, and it stitches the screen into one tall image, entirely on device. The UI and docs are in Chinese.*

<p>
  <img src="LongScreenshot/Assets.xcassets/AppIcon.appiconset/icon-1024.png" width="120" alt="一图到底的图标">
</p>

## 能做什么

| 功能 | 系统要求 |
| --- | --- |
| 滚动截图：滑到哪接到哪，可以从控制中心开始，停下自动存相册 | iOS 27 |
| 录屏转长图：把系统录屏的视频转成一张长图 | iOS 18 起 |
| 截图拼接：把 2 到 20 张连续截图拼成一张 | iOS 18 起 |
| 裁剪、调接缝、打码、标注、导出 PDF | iOS 18 起 |

只支持竖向滚动。完整用法、代码结构和已知限制见 [docs/说明.md](docs/说明.md)。

## 编译和运行

需要 Xcode 27 或更高版本，没有第三方依赖。

1. 用 Xcode 打开 `LongScreenshot.xcodeproj`。
2. 在 LongScreenshot 和 LongScreenshotControls 两个 target 的 Signing & Capabilities 里选自己的 Team，并把 bundle id 改成自己的。扩展的 bundle id 要以 App 的为前缀。
3. 选一台 iOS 18.0 或更高的 iPhone 运行。滚动截图只能在 iOS 27 真机上用，模拟器里只能用录屏转长图和截图拼接。

工程文件由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成。改过 `project.yml` 后运行 `xcodegen generate`，它会清掉在 Xcode 里选的 Team。

## 原理

- **滚动截图**：用 ScreenCaptureKit 逐帧取屏幕画面，算出相邻两帧的滚动位移，只把新露出来的行写进 PNG。边滚边写，内存里不持有整张长图。
- **去掉重复的顶栏和底栏**：比较滚动时哪些行不动，估计出固定栏的高度，只在开头保留一次标题栏。
- **截图拼接**：先算出每处接缝的方案，再按方案渲染；没有重叠时会指出是哪几张之间漏了，不会硬接。

入口在 `LongScreenshot/Capture/ScrollCaptureSession.swift` 和 `LongScreenshot/Stitching/ImageStitcher.swift`。

## 隐私

App 不联网、不收集数据、不跟踪。画面只在本机处理。[隐私政策](https://jotbee.app/longshot-privacy.html)

## 反馈

遇到拼错、漏行，请提 issue，写明机型、系统版本和截的是什么页面。附图前请先遮掉个人信息。

暂时不接收代码合并请求。

## 许可证

代码按 [GPL-3.0](LICENSE) 开源：可以使用、修改和分发，分发修改版时要以同样的许可证公开源码。

“一图到底”和 JotBee 的名称、图标不在许可范围内。发布你自己的版本时，请换掉名称、图标和 bundle id，以及 `PromotedApps.swift` 里的推荐内容。

Copyright (C) 2026 ClearSky
