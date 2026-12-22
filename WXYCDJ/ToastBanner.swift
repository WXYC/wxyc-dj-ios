//
//  ToastBanner.swift
//  WXYCDJ
//
//  The transient bottom capsule SearchView shows for the QR Reject outcome,
//  moved out of SearchView unchanged so another presenter can show the same
//  toast.
//
//  Created by Jake Bromberg on 12/21/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import SwiftUI

/// A dark capsule with a colored dot and one line of text, sliding in from
/// the bottom. The presenter owns the message, its 2.5 s lifetime, and the
/// slide-in transition (which belongs on the view its `if` inserts); this view
/// only draws it.
struct ToastBanner: View {
    /// The line of copy to show.
    let message: String
    /// `"red"`, `"amber"`, or anything else for green (`"ok"`), as
    /// `DeviceAuthView`'s `onDismissWithToast` reports it.
    let kind: String

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(kind == "red" ? Color.red : kind == "amber" ? Color.orange : Color.green)
                .frame(width: 8, height: 8)

            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: 0.11, green: 0.11, blue: 0.12))
        .clipShape(Capsule())
        .shadow(radius: 8)
        .padding(.bottom, 16)
    }
}
