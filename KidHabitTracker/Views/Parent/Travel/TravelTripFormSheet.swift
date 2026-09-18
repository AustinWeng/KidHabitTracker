// STUB — 合併時以對方版本為準
import SwiftUI
import SwiftData

/// U2 實作；U1 只呼叫。呈現為 .sheet。trip == nil 表示新增；非 nil 表示把照片
/// 加進既有旅行（標題／日期／參加者預填且可改）。
struct TravelTripFormSheet: View {
    let family: Family
    let trip: TravelTrip?
    let onSaved: () -> Void

    init(family: Family, trip: TravelTrip? = nil, onSaved: @escaping () -> Void) {
        self.family = family
        self.trip = trip
        self.onSaved = onSaved
    }

    var body: some View {
        Text("stub")
    }
}
