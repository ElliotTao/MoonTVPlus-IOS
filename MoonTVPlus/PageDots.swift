import SwiftUI

struct PageDots: View {
    let count: Int
    @Binding var page: Int
    var onPoster = false

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { box in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { number in
                            Button {
                                withAnimation { page = number }
                            } label: {
                                Circle()
                                    .fill(number == page ? (onPoster ? Color.white : Color.moon)
                                          : (onPoster ? Color.white.opacity(0.4) : Color.secondary.opacity(0.3)))
                                    .frame(width: 7, height: 7)
                                    .frame(width: 18, height: 24).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("第 \(number + 1) 页，共 \(count) 页")
                            .accessibilityAddTraits(page == number ? .isSelected : [])
                            .id(number)
                        }
                    }
                    .frame(minWidth: box.size.width)
                    .background(ScrollTarget(enabled: false))
                }
                .scrollDisabled(CGFloat(count * 18) <= box.size.width)
                .onAppear { proxy.scrollTo(page, anchor: .center) }
                .onChange(of: page) { value in
                    withAnimation { proxy.scrollTo(value, anchor: .center) }
                }
            }
        }
        .frame(height: 24)
    }
}
