import SwiftUI

/// An iPad has room an iPhone doesn't. What is laid out for it asks here, so the iPhone's own layout stays as it is.
enum Pad {
    static let on = UIDevice.current.userInterfaceIdiom == .pad
    /// Lines longer than this are hard to read.
    static let text: CGFloat = 720

    enum Home { case phone, column, beside }
    /// How the home page fits a window: as on the iPhone (a narrow window), a larger column, or the Mac on one
    /// side and what to do with it on the other.
    static func home(_ page: CGSize) -> Home {
        guard on, page.width >= 600, page.height >= 560 else { return .phone }
        return page.width >= 900 && page.width > page.height ? .beside : .column
    }

    /// Room for the list and what is chosen in it.
    static func split(_ width: CGFloat) -> Bool { on && width >= 820 }
}

extension GeometryProxy {
    /// How far down an iPad's own window buttons reach over the page; 0 on iPhone and when it fills the display.
    var windowButtons: CGFloat {
        #if compiler(>=6.2)   // Xcode 26: older ones don't know containerCornerInsets
        if #available(iOS 26, *), Pad.on { max(0, containerCornerInsets.topLeading.height - safeAreaInsets.top) } else { 0 }
        #else
        0
        #endif
    }
}

extension View {
    /// On iPad a column in the middle, with lines of a comfortable length; nothing on iPhone.
    @ViewBuilder func padColumn(_ width: CGFloat = Pad.text) -> some View {
        if Pad.on { frame(maxWidth: width).frame(maxWidth: .infinity) } else { self }
    }

    /// On iPad a sheet to read in, as large as a page; nothing on iPhone.
    @ViewBuilder func padPage() -> some View {
        if #available(iOS 18, *), Pad.on { presentationSizing(.page) } else { self }
    }
}
