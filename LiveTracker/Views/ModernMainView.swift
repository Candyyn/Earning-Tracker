//
//  ModernMainView.swift
//  LiveTracker
//
//  Created by Emil Magnusson on 2025-10-01.
//

import SwiftUI


struct EarningsAuraWrapper: View {
    var vm: EarningsViewModel
    
    var body: some View {
        let progress = min(vm.currentEarnings.doubleValue / 25000.0, 1.0)
        EarningsAuraView(shiftType: vm.currentType(for: Date()), progress: progress)
    }
}

struct EarningsDisplayView: View {
    var vm: EarningsViewModel
    let showsEarnings: Bool
    
    
    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 4) {
                Text("Intjänat")
                    .textCase(.uppercase)
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .fontWeight(.semibold)
                    .accessibilityHidden(true)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            
            Text(showsEarnings ? formattedEarnings : "***,**")
                .contentTransition(.numericText(value: vm.currentEarnings.doubleValue))
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .animation(.easeInOut(duration: 0.2), value: vm.currentEarnings)
                .foregroundStyle(.primary)
                .privacySensitive()
                .accessibilityLabel(showsEarnings ? Text(formattedEarnings) : Text("Belopp dolt"))
            
            TextShimmer(vm: vm, duration: 2)
                .font(.subheadline)
        }
    }

    private var formattedEarnings: String {
        SwedishMarket.currencyWithOre(vm.currentEarnings)
    }
}

struct ModernMainView: View {
    private struct ShiftLinkRequest: Identifiable {
        let id = UUID()
        let link: ShiftDeepLink
    }

    var vm: EarningsViewModel
    var sm: SettingsViewModel

    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .title2) private var actionButtonSize: CGFloat = 65
    @State private var showSettings = false
    @State private var showShifts = false
    @State private var showEarnings = false
    @State private var shiftLinkRequest: ShiftLinkRequest?
    
    var body: some View {
        ZStack {
            // Background Aura
            EarningsAuraWrapper(vm: vm)
                .ignoresSafeArea()
            
            // Glass overlay
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            
            VStack(spacing: 40) {
                
                Spacer()
                
                // Central Glass Capsule
                Button(action: { showEarnings = true }) {
                    EarningsDisplayView(vm: vm, showsEarnings: sm.showEarned)
                        .padding(.vertical, 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .redacted(reason: sm.showEarned ? [] : .privacy)
                .accessibilityHint("Visar månadens intjänade belopp, timmar och skatteåterbäring.")
                .accessibilityIdentifier("dashboard.earnings")
                
                Spacer()
                
                // Floating Action Buttons
                HStack(spacing: 40) {
                    Button(action: { showShifts.toggle() }) {
                        Image(systemName: "calendar")
                            .font(.title2)
                            .foregroundStyle(.primary)
                            .frame(width: actionButtonSize, height: actionButtonSize)
                            .background(.ultraThinMaterial, in: Circle())
                            .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 5)
                            .overlay(Circle().stroke(Color.white.opacity(0.15), lineWidth: 1))
                            .accessibilityLabel("Arbetspass")
                    }
                    .accessibilityIdentifier("dashboard.shifts")

                    Button(action: { showSettings.toggle() }) {
                        Image(systemName: "gearshape")
                            .font(.title2)
                            .foregroundStyle(.primary)
                            .frame(width: actionButtonSize, height: actionButtonSize)
                            .background(.ultraThinMaterial, in: Circle())
                            .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 5)
                            .overlay(Circle().stroke(Color.white.opacity(0.15), lineWidth: 1))
                            .accessibilityLabel("Inställningar")
                    }
                    .accessibilityIdentifier("dashboard.settings")
                }
                .padding(.bottom, 40)
            }
        }
        .sheet(isPresented: $showEarnings) {
            NavigationStack {
                EarningsView(viewModel: vm)
                    .toolbar {
                        ToolbarItem {
                            Button("Klar") { showEarnings = false }
                        }
                    }
            }
            .presentationBackground(.regularMaterial)
            .redacted(reason: sm.showEarned ? [] : .privacy)
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView(viewModel: sm, earningsViewModel: vm)
                    .toolbar {
                        ToolbarItem {
                            Button("Klar") { showSettings.toggle() }
                        }
                    }
            }
            .presentationBackground(.regularMaterial)
            .redacted(reason: sm.showEarned ? [] : .privacy)
        }
        .sheet(isPresented: $showShifts, onDismiss: {
            shiftLinkRequest = nil
        }) {
            NavigationStack {
                ShiftView(
                    viewModel: vm,
                    requestedLink: shiftLinkRequest?.link
                )
                    .id(shiftLinkRequest?.id)
                    .toolbar {
                        // Opposite "+", so the two are not mixed up.
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Klar") { showShifts.toggle() }
                        }
                    }
            }
            .presentationBackground(.regularMaterial)
            .redacted(reason: sm.showEarned ? [] : .privacy)
        }
        .fullScreenCover(isPresented: Binding(
            get: { !sm.hasCompletedOnboarding },
            set: { if !$0 { sm.hasCompletedOnboarding = true } }
        )) {
            OnboardingView(settings: sm, earningsViewModel: vm)
        }
        .task {
            vm.start()
        }
        .onOpenURL(perform: openDeepLink)
        .onChange(of: showSettings || showEarnings) { _, isPresented in
            if !isPresented, shiftLinkRequest != nil, !showShifts {
                showShifts = true
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                vm.start()
            case .inactive, .background:
                vm.stop()
            @unknown default:
                vm.stop()
            }
        }
        .alert("Dataproblem", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private func openDeepLink(_ url: URL) {
        guard let link = ShiftDeepLink(url: url) else { return }
        shiftLinkRequest = ShiftLinkRequest(link: link)
        if showSettings || showEarnings {
            showSettings = false
            showEarnings = false
        } else {
            showShifts = true
        }
    }
}
