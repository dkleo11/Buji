# 布迹 (Buji)

面向布料爱好者的 iOS 记录应用：拍照识别布料的颜色与花纹，管理你的布料收藏与缝纫作品。

## 功能

- 📷 拍照 / 选图，自动识别布料颜色与花纹类型（Core ML，完全离线）
- 🗂️ 布料库管理：收藏、标签、检索
- 🎨 备选应用图标切换（设置 › 外观）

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

ML 部分只包含代码；数据集、虚拟环境与训练产物不入库。App 内置的 Core ML 模型（FabricPatternNet、MobileCLIP）为发布产物，随 app 打包。

## 构建

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 驱动，勿直接手改 pbxproj：

```bash
xcodegen generate
xcodebuild -project Buji.xcodeproj -scheme Buji -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## License

MIT
