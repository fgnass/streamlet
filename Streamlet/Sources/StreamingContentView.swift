import SwiftUI
import WebKit

struct StreamingContentView: View {
    @ObservedObject var playerState: PlayerState
    var onWebViewChange: (WKWebView?) -> Void
    @State private var webView: WKWebView? = nil
    @StateObject private var popupCoordinator = WebPopupCoordinator()
    /// The loading screen stays until the page has loaded and the icon animation is complete.
    @State private var showsLoading = false
    @State private var loadingStart = Date()

    var body: some View {
        ZStack {
            // Base content
            Group {
                switch playerState.dataSource {
                case .mock:
                    ServiceChooserView(playerState: playerState)
                        .ignoresSafeArea()
                case .webService(let urlString):
                    if let url = URL(string: urlString) {
                        ServiceWebView(
                            url: url,
                            playerState: playerState,
                            webView: Binding(
                                get: { webView },
                                set: { newValue in
                                    webView = newValue
                                    onWebViewChange(newValue)
                                }
                            ),
                            popupCoordinator: popupCoordinator
                        )
                        .id(urlString) // ensure a fresh WKWebView on URL change
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // The page starts below the title bar: the title bar takes the clicks
                        // there (to drag the window), so the page could not get them.
                        // The title bar continues the top edge of the page.
                        .background(
                            ZStack {
                                Color(nsColor: .windowBackgroundColor)
                                if let edge = playerState.pageEdge {
                                    Image(nsImage: edge)
                                        .resizable()
                                        .interpolation(.medium)
                                }
                            }
                            .ignoresSafeArea()
                        )
                    } else {
                        ServiceChooserView(playerState: playerState)
                            .ignoresSafeArea()
                    }
                }
            }

            // The icon animation covers the page while it loads.
            if showsLoading, case .webService = playerState.dataSource {
                ServiceLoadingView(playerState: playerState)
                    .transition(.opacity)
            }

            // Overlay chooser when changing service while keeping current webview alive
            if playerState.isShowingServiceChooserOverlay {
                ServiceChooserView(playerState: playerState)
            }

            // Popups are managed by WebPopupCoordinator like in example.swift
        }
        .onAppear { loadingChanged(playerState.isServicePageLoading) }
        .onChange(of: playerState.isServicePageLoading) { loadingChanged($0) }
        .onChange(of: playerState.dataSource) { _ in
            // Try to pause via media session first
            playerState.webViewControl?.send(.pause)
            // Then pause and tear down the old webview explicitly before switching
            webView?.evaluateJavaScript("(() => { try { document.querySelectorAll('audio,video').forEach(el => el.pause()); } catch (e) {} return true; })();", completionHandler: nil)
            webView?.stopLoading()
            // Close any active popup panels
            popupCoordinator.closeAll()
            onWebViewChange(nil)
            webView = nil
        }
    }

    private func loadingChanged(_ loading: Bool) {
        if loading {
            showsLoading = true
            loadingStart = Date()
        } else if showsLoading {
            // A short hold on the complete icon before it fades out.
            let remaining = AnimatedAppIcon.duration + 0.3 - Date().timeIntervalSince(loadingStart)
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, remaining)) {
                guard !playerState.isServicePageLoading else { return }
                withAnimation(.easeOut(duration: 0.35)) { showsLoading = false }
            }
        }
    }
}
