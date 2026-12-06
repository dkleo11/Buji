# 布迹 (Buji)

面向布料爱好者的 iOS 记录应用：拍照识别布料的颜色与花纹，管理你的布料收藏与缝纫作品。

## 功能

- 📷 拍照 / 选图，自动识别布料颜色与花纹类型（Core ML，完全离线）
- 🗂️ 布料库管理：收藏、备注、筛选、排序，记录尺寸与价格并实时计算剩余面积与剩余价值
- 🧵 辅料管理：按米或按个记录单价与库存，随时估算成本
- ✂️ 作品记录：记下制作日期、时长、用了哪块布多少面积、用了哪些辅料，自动算出总成本；「用后废弃」的碎布成本一并计入
- 💾 数据管理：本地备份导出 / 导入，支持换机迁移
- 🔄 自动检查更新：打开 App 自动检查新版本，发现更新提示一次（同一版本只提示一次）；设置 › 更新里也可手动检查
- 🎨 深浅色模式与备选应用图标切换（设置 › 外观）

界面截图与更新说明见 <https://dkleo11.github.io/Buji/>。

## 版本

当前版本 **1.1.0**（build 3）。更新内容见 [RELEASE_NOTES_1.1.0.md](RELEASE_NOTES_1.1.0.md)。

## 安装

通过 AltStore 侧载（未签名 IPA，用你自己的 Apple ID 重签）：

1. 添加软件源：`https://dkleo11.github.io/Buji/source.json`
2. 在 AltStore 中下载「布迹」

要求：iOS 17.0+

## 项目结构

```
Buji/        # SwiftUI app 本体
ml/          # ML 部分：训练与实验代码
```

ML 部分只包含代码；数据集、虚拟环境与训练产物不入库。

### Core ML 模型

App 依赖三个 Core ML 模型（FabricPatternNet、MobileClipS0Image、MobileClipS1Image），因超过 GitHub 仓库文件限制，模型源文件（`.mlpackage`）不进 git，挂在 [Release 附件](https://github.com/dkleo11/Buji/releases) `Buji-Models-<版本>.zip`。构建前解压到 `Buji/Resources/Models/` 即可。

模型自 1.0.0 起未改动，1.0.1 沿用 [`Buji-Models-1.0.0.zip`](https://github.com/dkleo11/Buji/releases/download/v1.0.0/Buji-Models-1.0.0.zip)，无需重复下载新附件。

## 构建

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 驱动，勿直接手改 pbxproj：

```bash
xcodegen generate
xcodebuild -project Buji.xcodeproj -scheme Buji -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## License

MIT
