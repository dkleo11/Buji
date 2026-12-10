# 布迹 (Buji)

面向布料爱好者的 iOS 记录应用：拍照识别布料的颜色与花纹，管理你的布料收藏与缝纫作品。

## 功能

- 📷 拍照 / 选图，自动识别布料颜色与花纹类型（Core ML；识别模型按需下载一次，之后完全离线）
- 🗂️ 布料库管理：收藏、备注、筛选、排序，记录尺寸与价格并实时计算剩余面积与剩余价值
- 🧵 辅料管理：按米或按个记录单价与库存，随时估算成本
- ✂️ 作品记录：记下制作日期、时长、用了哪块布多少面积、用了哪些辅料，自动算出总成本；「用后废弃」的碎布成本一并计入
- 💾 数据管理：本地备份导出 / 导入，支持换机迁移
- 🔄 自动检查更新：打开 App 自动检查新版本，发现更新提示一次（同一版本只提示一次）；设置 › 更新里也可手动检查
- 🎨 深浅色模式与备选应用图标切换（设置 › 外观）

界面截图与更新说明见 <https://dkleo11.github.io/Buji/>。

## 版本

当前版本 **1.3.1**（build 6）。更新内容见 [RELEASE_NOTES_1.3.1.md](RELEASE_NOTES_1.3.1.md)。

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

App 依赖三个 Core ML 模型（FabricPatternNet、MobileClipS0Image、MobileClipS1Image）。自 1.2.0 起模型不进安装包，运行时按需下载：首次需要时从模型仓库 [`dkleo11/buji-coreml-model`](https://github.com/dkleo11/buji-coreml-model) 的 Release `models-1.0.0` 下载 `Buji-RecognitionModels-1.0.0.zip`（含三个 .mlmodelc），解压到 Application Support/BujiModels/，之后完全离线。

下载不到时也支持手动安装（1.3.0 起）：用 Safari 打开上面同一 Release 页，在 Assets 里下载 `Buji-RecognitionModels-1.0.0.zip`，回到 App 点「设置 › 数据管理 › 从文件导入模型包」选中该 zip（不用解压；已解压的文件夹也可以）。导入时会校验三个模型是否齐全、能否被 Core ML 加载，失败会提示且不覆盖已装模型。入口与实现见 `ModelStore.swift`、`ModelImportSheet.swift`。

模型源文件（`.mlpackage`）超过 GitHub 仓库文件限制，不进 git，本地放 `ml/models/`（已 gitignore）。旧打包附件 `Buji-Models-1.0.0.zip`（.mlpackage 版）仍挂在 v1.0.0 Release。

模型自 1.0.0 起未改动：1.2.0 只是换了分发方式（mlpackage 进包 → mlmodelc 按需下载），1.3.0 增加了手动导入通道，识别效果不变。

## 构建

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 驱动，勿直接手改 pbxproj：

```bash
xcodegen generate
xcodebuild -project Buji.xcodeproj -scheme Buji -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## License

MIT
