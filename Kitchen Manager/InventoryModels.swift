import SwiftUI

struct InventoryItemInsight {
    enum Focus {
        case critical
        case upcoming
    }

    let status: InventoryStatusInfo?
    let focus: Focus?
    let detail: String
    let sortRank: Int
}
