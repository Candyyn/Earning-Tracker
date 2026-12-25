//
//  TextShimmer.swift
//  LiveTracker
//
//  Created by Emil Magnusson on 2026-06-25.
//

import SwiftUI

struct TextShimmer: View {
    var vm: EarningsViewModel
    let duration: Double
    
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var shimmerColor: Color {
        let type = vm.currentShiftType
        switch type {
        case .day: return .secondary
        case .evening: return .orange
        case .night: return .indigo
        case .weekend: return .pink
        case .holiday, .holidayMajor: return .red
        }
    }

    var body: some View {
        let text: String = if !vm.isWorking {
            String(localized: "Inte i arbete just nu")
        } else if vm.isOnBreak() {
            String(localized: "Rast")
        } else {
            "\(SwedishMarket.currencyWithOre(vm.currentlyHourly))/\(String(localized: "tim"))"
        }
        
        ZStack {
            // Shrinks rather than touching the edges at the largest text sizes.
            Text(text)
                .contentTransition(.numericText(value: vm.currentlyHourly.doubleValue))
                .animation(.default, value: vm.currentEarnings)
                .font(.subheadline.weight(.bold).monospaced())
                // The secondary style is too faint on the moving background.
                .foregroundStyle(Color.primary.opacity(0.75))
                .privacySensitive()
            
            if !reduceMotion {
                Text(text)
                    .contentTransition(.numericText(value: vm.currentlyHourly.doubleValue))
                    .animation(.default, value: vm.currentEarnings)
                    .font(.subheadline.weight(.bold).monospaced())
                    // Blended, since the plain colors are hard to read as text.
                    .foregroundStyle(shimmerColor.mix(with: .primary, by: 0.4))
                    .privacySensitive()
                    .accessibilityHidden(true)
                    .phaseAnimator([false, true]) { content, phase in
                        content
                            .mask {
                                Rectangle()
                                    .fill(LinearGradient(gradient: Gradient(colors: [.clear, .black, .clear]), startPoint: .leading, endPoint: .trailing))
                                    .frame(width: 100)
                                    .rotationEffect(.degrees(20))
                                    .offset(x: phase ? 200 : -200)
                            }
                    } animation: { phase in
                        .linear(duration: duration)
                    }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }
}
