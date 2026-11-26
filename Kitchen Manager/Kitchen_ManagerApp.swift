//
//  Kitchen_ManagerApp.swift
//  Kitchen Manager
//
//  Created by x j zou on 3/21/26.
//

import SwiftUI
import CoreText

@main
struct Kitchen_ManagerApp: App {
    @State private var store = KitchenStore()
    
    init() {
        if let font = Bundle.main.url(forResource: "HearthDisplay", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
        }
    }
}
