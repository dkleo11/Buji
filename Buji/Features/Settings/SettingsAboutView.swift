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
                    text: "纽扣、拉链、花边、线……按米或按个记录单价和库存，随时算成本。"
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
                .frame(width: 28)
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
