import SwiftUI

/// 软件介绍：三个主要功能各一段
struct SettingsAboutView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                Text("布迹")
                    .font(.title2.weight(.semibold))
                    .frame(maxWidth: .infinity)
                Text("帮你管好每一块布，算清每一件手工的成本。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)

                aboutRow(
                    icon: "square.stack.3d.up",
                    title: "布料",
                    text: "拍一张照片，自动识别颜色和花纹，按颜色或花纹浏览。记下尺寸和价格，用了多少一目了然。"
                )
                aboutRow(
                    icon: "scissors",
                    title: "辅料",
                    // 与 SupplyCategory 的实际分类一致（扣子/花边/拉链/松紧带/布衬/填充物/其他）
                    text: "扣子、花边、拉链、松紧带、布衬、填充物……按米或按个记录单价和库存，随时算成本。"
                )
                aboutRow(
                    icon: "paintbrush",
                    title: "作品",
                    text: "记下制作时间、用了哪块布多少面积、用了哪些辅料，自动算出总成本。碎布用完不能再用的，直接标记废弃，废弃的成本算进这件作品。"
                )
            }
            .padding(20)
        }
        .navigationTitle("软件介绍")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func aboutRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                // 固定 28pt 宽在大字号下会被图标自身撑出并压到正文；minWidth 保留默认宽度，AX 字号时随图标变宽
                .frame(minWidth: 28, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
