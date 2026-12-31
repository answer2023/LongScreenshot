import SwiftUI

/// iPhone 示意图。按固定画布画好后整体缩放，里面的字是图的一部分，不跟随字号。
struct GuidePhone: View {
    let scene: Int
    let frame: Int
    /// 不自动停：停住那一帧画成再点一次控制中心按钮。
    var stopsManually = false
    /// 读的是外面的深浅色，示意图里面固定按浅色画。
    @Environment(\.colorScheme) private var colorScheme

    private static let ownIcon = "arrow.up.and.down.text.horizontal"
    private static let canvas = CGSize(width: 220, height: 440)

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / Self.canvas.width, geometry.size.height / Self.canvas.height)
            phone
                .frame(width: Self.canvas.width, height: Self.canvas.height)
                .scaleEffect(scale)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .aspectRatio(Self.canvas.width / Self.canvas.height, contentMode: .fit)
        .environment(\.colorScheme, .light)
        .dynamicTypeSize(.large)
    }

    private var phone: some View {
        ZStack {
            switch scene {
            case 0: addControl
            case 1: start
            case GuideScene.switchApp: switchApp
            case GuideScene.record: record
            default: scroll
            }
        }
        .frame(width: 204, height: 424)
        .clipShape(.rect(cornerRadius: 30))
        .overlay(alignment: .top) {
            Capsule()
                .fill(.black)
                .frame(width: 58, height: 17)
                .overlay(alignment: .trailing) {
                    // 采集开始后的录制指示。
                    if isRecording {
                        Circle().fill(.red).frame(width: 7, height: 7).padding(.trailing, 7)
                    }
                }
                .padding(.top, 7)
        }
        .padding(8)
        .background(colorScheme == .dark ? Palette.phoneFrameDark : Palette.ink, in: .rect(cornerRadius: 38))
        .overlay(RoundedRectangle(cornerRadius: 38).strokeBorder(.gray.opacity(0.6), lineWidth: 1.5))
    }

    private var isRecording: Bool {
        (scene == 1 && frame == 6) || (scene == 2 && frame < 4) || scene == GuideScene.switchApp
            || (scene == GuideScene.record && (2...4).contains(frame))
    }

    // MARK: 第 1 步

    private var addControl: some View {
        ZStack {
            page(offset: 0)
            Group {
                controlCenter(hasTile: frame == 5, editing: frame >= 3, highlightTile: frame == 5)
                if frame == 4 { gallery.transition(.move(edge: .bottom)) }
            }
            .offset(y: frame == 0 ? -424 : 0)
            switch frame {
            case 0: finger(x: 174, y: 14, tapping: false)
            case 1: finger(x: 160, y: 190, tapping: false)
            case 2: finger(x: 26, y: 40, tapping: true)
            case 3: finger(x: 102, y: 396, tapping: true)
            case 4: finger(x: 102, y: 166, tapping: true)
            default: EmptyView()
            }
        }
    }

    private var gallery: some View {
        VStack(spacing: 10) {
            Capsule().fill(Palette.ink.opacity(0.25)).frame(width: 34, height: 4).padding(.top, 8)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                Text(verbatim: AppName.text)
                Spacer()
            }
            .font(.system(size: 12))
            .padding(8)
            .background(Palette.paper, in: .rect(cornerRadius: 10))
            HStack(spacing: 10) {
                tile(icon: Self.ownIcon, isOurs: true)
                Text(verbatim: AppName.text).font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(10)
            .background(Palette.paper, in: .rect(cornerRadius: 14))
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 14).fill(Palette.ink.opacity(0.05)).frame(height: 56)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .foregroundStyle(Palette.ink)
        .background(.white, in: .rect(cornerRadius: 24))
        .padding(.top, 76)
    }

    private func controlCenter(hasTile: Bool, editing: Bool, highlightTile: Bool,
                               tileIcon: String = ownIcon) -> some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Palette.sand, Palette.paper], startPoint: .top, endPoint: .bottom)
            Image(systemName: "plus")
                .position(x: 26, y: 40)
            Image(systemName: "power")
                .position(x: 178, y: 40)
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    block(width: 80, height: 80, icon: "wifi")
                    block(width: 80, height: 80, icon: "play.fill")
                }
                HStack(spacing: 12) {
                    tile(icon: "flashlight.off.fill")
                    tile(icon: "timer")
                    tile(icon: "camera.fill")
                    if hasTile {
                        tile(icon: tileIcon, isOurs: tileIcon == Self.ownIcon)
                            .overlay { if highlightTile { ring(cornerRadius: 22) } }
                    } else {
                        Color.clear.frame(width: 34, height: 34)
                    }
                }
            }
            .frame(width: 204)
            .padding(.top, 76)
            if editing {
                Label {
                    Text(verbatim: "添加控制")
                } icon: {
                    Image(systemName: "plus.circle.fill")
                }
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(.white, in: .capsule)
                .position(x: 102, y: 396)
            }
        }
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(Palette.ink)
    }

    // MARK: 第 2 步

    private var start: some View {
        ZStack {
            page(offset: 0)
            if frame == 0 { badge("要截的页面").position(x: 102, y: 212) }
            controlCenter(hasTile: true, editing: false, highlightTile: frame == 2 || frame == 3)
                .offset(y: frame == 0 || frame == 6 ? -424 : 0)
            if frame == 4 || frame == 5 {
                Palette.shade.opacity(0.16)
                shareDialog.transition(.scale(scale: 0.85).combined(with: .opacity))
            }
            switch frame {
            case 1: finger(x: 172, y: 120, tapping: false)
            case 2: finger(x: 172, y: 250, tapping: false)
            case 3: finger(x: 171, y: 185, tapping: true, ringed: true)
            case 5: finger(x: 128, y: 251, tapping: true, ringed: true)
            default: EmptyView()
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Palette.orange, in: .capsule)
    }

    // MARK: 从 App 里开始后切过去

    private var switchApp: some View {
        ZStack {
            homeScreen
            if frame < 2 {
                ownApp
                    .clipShape(.rect(cornerRadius: 26))
                    .scaleEffect(frame == 1 ? 0.62 : 1)
                    .offset(y: frame == 1 ? -40 : 0)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
            if frame > 2 { page(offset: frame == 4 ? 160 : 0).transition(.scale(scale: 0.2).combined(with: .opacity)) }
            switch frame {
            case 0: finger(x: 102, y: 396, tapping: false)
            case 1: finger(x: 102, y: 270, tapping: false)
            case 2: finger(x: 78, y: 178, tapping: true)
            case 3: finger(x: 90, y: 320, tapping: false)
            default: finger(x: 90, y: 170, tapping: false)
            }
        }
    }

    private var ownApp: some View {
        VStack(spacing: 12) {
            Text(verbatim: AppName.text).font(.system(size: 18, weight: .bold))
            Text(verbatim: "已经开始录了").font(.system(size: 13))
            Spacer()
            Capsule().fill(.white).frame(width: 78, height: 5).padding(.bottom, 8)
        }
        .padding(.top, 60)
        .frame(width: 204, height: 424)
        .foregroundStyle(.white)
        .background(Palette.blue)
    }

    private var homeScreen: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Palette.sand, Palette.paper], startPoint: .top, endPoint: .bottom)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 12), count: 4), spacing: 16) {
                ForEach(0..<16, id: \.self) { item in
                    RoundedRectangle(cornerRadius: 9)
                        .fill(.white.opacity(item == 9 ? 1 : 0.8))
                        .frame(width: 36, height: 36)
                        .overlay {
                            if item == 9 {
                                Image(systemName: "doc.text.fill").font(.system(size: 17)).foregroundStyle(Palette.blue)
                            }
                        }
                }
            }
            .padding(.top, 56)
        }
    }

    private var shareDialog: some View {
        VStack(spacing: 12) {
            Text(verbatim: "屏幕共享").font(.system(size: 16, weight: .bold))
            HStack {
                Image(systemName: "arrow.up.and.down.text.horizontal")
                Text(verbatim: AppName.text)
                Spacer()
                Image(systemName: "checkmark").foregroundStyle(Palette.blue)
            }
            .font(.system(size: 13))
            .padding(10)
            .background(Palette.paper, in: .rect(cornerRadius: 10))
            Text(verbatim: "共享整个屏幕")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Palette.blue, in: .capsule)
                .overlay { if frame == 5 { ring(cornerRadius: 24) } }
        }
        .foregroundStyle(Palette.ink)
        .padding(14)
        .background(.white, in: .rect(cornerRadius: 22))
        .shadow(color: Palette.ink.opacity(0.25), radius: 10, y: 4)
        .frame(width: 176)
        .frame(width: 204, height: 424)
        .overlay(alignment: .top) {
            if frame == 5 {
                Text(verbatim: "点它就开始")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Palette.orange, in: .capsule)
                    .padding(.top, 320)
            }
        }
    }

    // MARK: 第 3 步

    /// 页面滚过的距离。
    private var scrolled: CGFloat {
        switch frame {
        case 0: 0
        case 1: 120
        default: 250
        }
    }

    private var scroll: some View {
        ZStack {
            page(offset: scrolled)
            if frame < 5 {
                longImage(width: 44, height: 90 + scrolled * 0.6)
                    .position(x: 166, y: 40 + (90 + scrolled * 0.6) / 2)
            }
            if stopsManually {
                controlCenter(hasTile: true, editing: false, highlightTile: frame == 3)
                    .offset(y: frame == 3 ? 0 : -424)
            } else if frame == 3 {
                Image(systemName: "hourglass")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(Palette.ink.opacity(0.85), in: .circle)
                    .position(x: 80, y: 212)
            }
            if frame == 4 {
                savedBadge
                    .position(x: 80, y: 212)
                    .transition(.scale.combined(with: .opacity))
            }
            if frame == 5 { editor.transition(.move(edge: .bottom)) }
            switch frame {
            case 0: finger(x: 70, y: 320, tapping: false)
            case 1: finger(x: 70, y: 200, tapping: false)
            case 2: finger(x: 70, y: 150, tapping: false)
            case 3 where stopsManually: finger(x: 171, y: 185, tapping: true, ringed: true)
            default: EmptyView()
            }
        }
    }

    private var savedBadge: some View {
        Label {
            Text(verbatim: "已保存")
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
        .font(.system(size: 16, weight: .bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Palette.ink, in: .capsule)
    }

    // MARK: 老系统：先录屏，再选视频

    private var record: some View {
        ZStack {
            page(offset: frame < 3 ? 0 : 160)
            controlCenter(hasTile: true, editing: false, highlightTile: frame < 2, tileIcon: "record.circle")
                .offset(y: frame < 2 ? 0 : -424)
            if frame == 5 {
                VStack(spacing: 18) {
                    Text(verbatim: AppName.text).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink)
                    longImage(width: 84, height: 250)
                    savedBadge
                }
                .padding(.top, 14)
                .frame(width: 204, height: 424)
                .background(Palette.paper)
                .transition(.move(edge: .bottom))
            }
            switch frame {
            case 0: finger(x: 171, y: 250, tapping: false)
            case 1: finger(x: 171, y: 185, tapping: true, ringed: true)
            case 2: finger(x: 90, y: 320, tapping: false)
            case 3: finger(x: 90, y: 170, tapping: false)
            case 4: finger(x: 102, y: 22, tapping: true)
            default: EmptyView()
            }
        }
    }

    /// 逐渐变长的长图。
    private func longImage(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 4) {
            ForEach(0..<18, id: \.self) { row in
                RoundedRectangle(cornerRadius: 2)
                    .fill(row % 4 == 0 ? Palette.blue : Palette.softBlue)
                    .frame(height: row % 4 == 0 ? 16 : 7)
            }
        }
        .padding(5)
        .frame(width: width, height: height, alignment: .top)
        .clipped()
        .background(.white, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.orange, lineWidth: 2))
        .shadow(radius: 5)
    }

    private var editor: some View {
        ZStack {
            Palette.paper
            VStack(spacing: 14) {
                Text(verbatim: "编辑长图")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                VStack(spacing: 7) {
                    ForEach(0..<20, id: \.self) { row in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(row % 5 == 0 ? Palette.blue : Palette.softBlue)
                            .frame(height: row % 5 == 0 ? 24 : 7)
                    }
                }
                .padding(10)
                .frame(width: 100, height: 290, alignment: .top)
                .clipped()
                .background(.white)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Palette.orange).frame(width: 128, height: 3).padding(.bottom, 46)
                }
                Image(systemName: "crop")
                    .font(.system(size: 20))
                    .foregroundStyle(Palette.blue)
            }
            .padding(.top, 20)
        }
    }

    // MARK: 零件

    /// 被截的示意页面。
    private func page(offset: CGFloat) -> some View {
        VStack(spacing: 10) {
            ForEach(0..<8, id: \.self) { item in
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(item % 3 == 1 ? Palette.orange.opacity(0.35) : Palette.softBlue)
                        .frame(height: 52)
                    Capsule().fill(Palette.ink.opacity(0.25)).frame(height: 7)
                    Capsule().fill(Palette.ink.opacity(0.15)).frame(width: 110, height: 7)
                }
                .padding(10)
                .background(.white, in: .rect(cornerRadius: 12))
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 34)
        .offset(y: -offset)
        .frame(width: 204, height: 424, alignment: .top)
        .background(Palette.paper)
    }

    /// 我们自己的按钮用主色，在一排白按钮里一眼能找到。
    private func tile(icon: String, isOurs: Bool = false) -> some View {
        Image(systemName: icon)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isOurs ? .white : Palette.ink)
            .frame(width: 34, height: 34)
            .background(isOurs ? Palette.blue : .white, in: .circle)
    }

    private func block(width: CGFloat, height: CGFloat, icon: String) -> some View {
        Image(systemName: icon)
            .frame(width: width, height: height)
            .background(.white, in: .rect(cornerRadius: 22))
    }

    private func ring(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(Palette.orange, lineWidth: 3)
            .padding(-5)
    }

    /// 手指：x、y 是指尖点到的位置。目标上已经有高亮环时不再画点击圈。
    private func finger(x: CGFloat, y: CGFloat, tapping: Bool, ringed: Bool = false) -> some View {
        Finger(tapping: tapping, showsCircle: tapping && !ringed)
            .position(x: x, y: y)
    }
}

/// 点按的画面里，手指出现后按一下再弹回。
private struct Finger: View {
    let tapping: Bool
    let showsCircle: Bool
    @State private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if showsCircle {
                Circle()
                    .fill(Palette.orange.opacity(0.35))
                    .stroke(Palette.orange, lineWidth: 2)
                    .frame(width: 30, height: 30)
            }
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 34))
                .foregroundStyle(Palette.orange)
                .shadow(color: .white, radius: 1.5)
                .shadow(color: .black.opacity(0.4), radius: 3)
                .offset(x: 12, y: 18)
        }
        // 以指尖为中心缩放。
        .scaleEffect(isPressed ? 0.88 : 1)
        .task {
            guard tapping, !reduceMotion else { return }
            // 等画面切换完再按。
            try? await Task.sleep(for: .seconds(0.45))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { isPressed = true }
            try? await Task.sleep(for: .seconds(0.15))
            withAnimation(.easeOut(duration: 0.15)) { isPressed = false }
        }
    }
}
