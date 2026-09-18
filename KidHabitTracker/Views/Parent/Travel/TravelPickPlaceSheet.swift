// STUB — 合併時以對方版本為準
import SwiftUI

/// 手動選地點的回傳值（契約型別，U2 的正式版也放在這個檔案）。
struct TravelPickedPlace: Sendable, Equatable {
    var name: String
    var countryCode: String
    var adminArea: String
    var locality: String
    var latitude: Double
    var longitude: Double
}

/// U2 實作；U1 只呼叫。呈現為 .sheet。使用者選定後呼叫 onPick 並自行 dismiss。
struct TravelPickPlaceSheet: View {
    let initialQuery: String
    let onPick: (TravelPickedPlace) -> Void

    init(initialQuery: String = "", onPick: @escaping (TravelPickedPlace) -> Void) {
        self.initialQuery = initialQuery
        self.onPick = onPick
    }

    var body: some View {
        Text("stub")
    }
}
