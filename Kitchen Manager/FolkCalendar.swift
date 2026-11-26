import Foundation

/// Solar terms and lunar festivals computed on-device, so the persona can talk
/// about the season without the model guessing today's date in the folk
/// calendar.  Solar-term dates use the 21st-century approximation and are
/// accurate to the day for 2001–2099.
enum FolkCalendar {
    struct Moment: Equatable {
        let name: String
        let date: Date
        /// Negative for past moments.
        let daysAway: Int
    }

    struct Snapshot: Equatable {
        let date: Date
        let solarText: String
        let lunarText: String
        /// The latest solar term on or before today.
        let currentTerm: Moment
        let festivals: [String]
        /// Terms and festivals after today, within the look-ahead window.
        let upcoming: [Moment]

        var isTermDay: Bool { currentTerm.daysAway == 0 }
    }

    static let termNames = [
        "小寒", "大寒", "立春", "雨水", "惊蛰", "春分", "清明", "谷雨", "立夏", "小满", "芒种", "夏至",
        "小暑", "大暑", "立秋", "处暑", "白露", "秋分", "寒露", "霜降", "立冬", "小雪", "大雪", "冬至",
    ]
    private static let termConstants: [Double] = [
        5.4055, 20.12, 3.87, 18.73, 5.63, 20.646, 4.81, 20.1, 5.52, 21.04, 5.678, 21.37,
        7.108, 22.83, 7.5, 23.13, 7.646, 23.042, 8.318, 23.438, 7.438, 22.36, 7.18, 21.94,
    ]
    /// Known exceptions to the approximation, keyed by year and term index.
    private static let termCorrections: [Int: [Int: Int]] = [
        2008: [9: 1], 2016: [12: 1], 2002: [14: 1], 2019: [0: -1], 2021: [23: -1],
        2026: [3: -1], 2082: [1: 1], 2084: [5: 1], 2089: [19: 1, 20: 1],
    ]

    private static let lunarFestivals: [Int: [Int: String]] = [
        1: [1: "春节", 15: "元宵节"],
        2: [2: "龙抬头"],
        5: [5: "端午节"],
        7: [7: "七夕"],
        8: [15: "中秋节"],
        9: [9: "重阳节"],
        12: [8: "腊八节", 23: "北方小年", 24: "南方小年"],
    ]

    /// Widely known food customs.  Anything not listed here is left out of the
    /// prompt rather than improvised by the model.
    static let customs: [String: String] = [
        "立春": "咬春，吃春饼、春卷",
        "惊蛰": "有的地方吃梨",
        "春分": "有的地方吃春菜、玩竖蛋",
        "清明": "吃青团，扫墓踏青",
        "谷雨": "喝谷雨茶，吃香椿",
        "立夏": "吃立夏蛋，有的地方称体重",
        "小满": "有的地方吃苦菜",
        "芒种": "有的地方煮青梅",
        "夏至": "北方讲究“冬至饺子夏至面”，这天吃面",
        "小暑": "有的地方“食新”，尝新米",
        "大暑": "有的地方喝伏茶、吃仙草",
        "立秋": "“贴秋膘”，吃顿肉",
        "处暑": "有的地方吃鸭子",
        "白露": "有的地方喝白露茶",
        "秋分": "有的地方吃秋菜",
        "寒露": "有的地方吃芝麻、登高",
        "霜降": "吃柿子",
        "立冬": "“补冬”，北方吃饺子，南方炖汤",
        "小雪": "腌菜、腌腊肉，南方有的地方吃糍粑",
        "大雪": "腌肉、灌香肠",
        "冬至": "“冬至大如年”，北方吃饺子，南方吃汤圆",
        "小寒": "有的地方吃菜饭",
        "大寒": "置办年货，有的地方吃糯米饭",
        "春节": "年夜饭之后，初一北方吃饺子，南方吃年糕",
        "元宵节": "吃元宵、汤圆，赏灯",
        "龙抬头": "吃龙须面、春饼，理发",
        "端午节": "吃粽子，挂艾草",
        "七夕": "有的地方吃巧果",
        "中秋节": "吃月饼，一家人吃团圆饭",
        "重阳节": "吃重阳糕，登高",
        "腊八节": "喝腊八粥，泡腊八蒜",
        "北方小年": "北方祭灶：送灶王爷上天，供糖瓜、灶糖，盼他“上天言好事”",
        "南方小年": "南方祭灶：送灶王爷上天，习俗和北方小年相同",
        "除夕": "吃年夜饭、守岁，不少地方这天把灶王爷接回家",
    ]

    static func snapshot(for date: Date = Date(), lookAheadDays: Int = 15) -> Snapshot {
        let calendar = gregorian
        let today = calendar.startOfDay(for: date)
        let year = calendar.component(.year, from: today)
        let terms = ((year - 1)...(year + 1)).flatMap { solarTerms(in: $0) }
            .map { Moment(name: $0.name, date: $0.date, daysAway: days(from: today, to: $0.date)) }
        let current = terms.last { $0.daysAway <= 0 } ?? terms[0]
        let upcomingTerms = terms.filter { (1...lookAheadDays).contains($0.daysAway) }
        let upcomingFestivals = (1...lookAheadDays).flatMap { offset -> [Moment] in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { return [] }
            return festivals(on: day).map { Moment(name: $0, date: day, daysAway: offset) }
        }
        return Snapshot(
            date: today,
            solarText: solarFormatter.string(from: today),
            lunarText: lunarText(for: today),
            currentTerm: current,
            festivals: festivals(on: today),
            upcoming: (upcomingTerms + upcomingFestivals).sorted { $0.daysAway < $1.daysAway }
        )
    }

    static func solarTerms(in year: Int) -> [(name: String, date: Date)] {
        let y = Double(year % 100)
        return termNames.indices.compactMap { index in
            // January and February terms belong to the previous year's leap cycle.
            let leapDays = Int(floor((index < 4 ? y - 1 : y) / 4))
            let day = Int(floor(y * 0.2422 + termConstants[index])) - leapDays
                + (termCorrections[year]?[index] ?? 0)
            guard let date = gregorian.date(from: DateComponents(year: year, month: index / 2 + 1, day: day)) else { return nil }
            return (termNames[index], date)
        }
    }

    static func festivals(on date: Date) -> [String] {
        var names: [String] = []
        let lunar = lunarDay(for: date)
        if !lunar.isLeap, let name = lunarFestivals[lunar.month]?[lunar.day] { names.append(name) }
        if let tomorrow = gregorian.date(byAdding: .day, value: 1, to: date) {
            let next = lunarDay(for: tomorrow)
            if !next.isLeap && next.month == 1 && next.day == 1 { names.append("除夕") }
        }
        return names
    }

    static func lunarText(for date: Date) -> String {
        let lunar = lunarDay(for: date)
        let months = ["正", "二", "三", "四", "五", "六", "七", "八", "九", "十", "冬", "腊"]
        let digits = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        let day: String
        switch lunar.day {
        case 1...10: day = "初" + digits[lunar.day - 1]
        case 11...19: day = "十" + digits[lunar.day - 11]
        case 20: day = "二十"
        case 21...29: day = "廿" + digits[lunar.day - 21]
        default: day = "三十"
        }
        return "农历" + (lunar.isLeap ? "闰" : "") + months[(lunar.month - 1) % 12] + "月" + day
    }

    private static func lunarDay(for date: Date) -> (month: Int, day: Int, isLeap: Bool) {
        // Noon avoids day-boundary differences between the two calendars.
        let noon = gregorian.date(byAdding: .hour, value: 12, to: gregorian.startOfDay(for: date)) ?? date
        let components = chinese.dateComponents([.month, .day, .isLeapMonth], from: noon)
        return (components.month ?? 1, components.day ?? 1, components.isLeapMonth ?? false)
    }

    private static func days(from start: Date, to end: Date) -> Int {
        gregorian.dateComponents([.day], from: start, to: gregorian.startOfDay(for: end)).day ?? 0
    }

    private static var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private static var chinese: Calendar {
        var calendar = Calendar(identifier: .chinese)
        calendar.timeZone = .current
        return calendar
    }

    private static var solarFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.calendar = gregorian
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter
    }
}
