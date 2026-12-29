import SwiftUI
import WebKit

enum DuoLayout {
    // Use full display proportions so neither safe areas nor the keyboard
    // change the distinction between an iPhone and the squarer Duo cover.
    static func isRegularPhone(_ size: CGSize) -> Bool {
        let short = min(size.width,size.height)
        return short > 0 && short < 490 && max(size.width,size.height) > short * 1.64
    }

    static func phoneLandscape(_ size: CGSize) -> Bool {
        size.width > size.height && isRegularPhone(size)
    }

    // Rotating the cover changes its orientation, not its display role.
    static func showsLibrary(_ size: CGSize) -> Bool {
        min(size.width, size.height) >= 490
    }
}

/// The offline tour uses only bundled scripts, images and sample recordings.
struct DemoTour: View {
    let phone: Bool
    let finish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ViewState private var complete = false
    @ViewState private var failed = false
    @ViewState private var retry = 0
    @ViewState private var ready = false
    @ViewState private var emphasis = false

    private func header() -> some View {
        let highlight = complete && !failed
        return HStack {
            Image("WheelLogo")
                .resizable()
                .scaledToFit()
                .frame(width:24,height:31)
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
            Text("Open Pod").bold().lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            Button(action:finish) {
                HStack(spacing:6) {
                    if highlight { Image(systemName:"checkmark").accessibilityHidden(true) }
                    Text(highlight ? LocalizedStringKey("Done") : LocalizedStringKey("Skip"))
                        .fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8).frame(minWidth:44)
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .accessibilityIdentifier("FinishGuide")
            .tint(highlight ? Color(red:0.06,green:0.45,blue:0.26) : .accentColor)
            .overlay {
                if highlight {
                    Capsule().stroke(.green,lineWidth:2.5).padding(-5)
                        .scaleEffect(emphasis ? 1.10 : 1)
                        .allowsHitTesting(false)
                }
            }
            .task(id:highlight) {
                emphasis = false
                guard highlight else { return }
                if voiceOver {
                    UIAccessibility.post(notification:.announcement,argument:NSLocalizedString("Demo complete",comment:""))
                }
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration:0.55).repeatCount(5,autoreverses:true)) { emphasis = true }
            }
        }
        .padding(.horizontal,36)
        .padding(.top,10)
    }

    var body: some View {
        VStack(spacing:6) {
            header()
            if failed {
                Spacer()
                Button("Demo unavailable. Try again.") {
                    complete = false
                    failed = false
                    ready = false
                    retry += 1
                }
                Spacer()
            } else {
                PlayerPreview(phone:phone, dark:true,
                              complete:$complete, failed:$failed, ready:$ready)
                    .id(retry)
                    .allowsHitTesting(false)
                    .overlay { if !ready { ProgressView() } }
                    .task(id:retry) {
                        try? await Task.sleep(for:.seconds(35))
                        if !Task.isCancelled && !ready { failed = true }
                    }
                if complete {
                    Label("Demo complete",systemImage:"checkmark.circle.fill")
                        .font(.headline).foregroundStyle(.green).padding(.vertical,8)
                }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color(.systemBackground))
    }
}

private struct PlayerPreview: UIViewRepresentable {
    let phone, dark: Bool
    @Binding var complete: Bool
    @Binding var failed: Bool
    @Binding var ready: Bool
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var state: PlayerPreview
        init(_ state:PlayerPreview) { self.state = state }
        func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
                  let event = message.body as? String else { return }
            if event == "coverFinished" { state.complete = true }
            if event == "unavailable" { state.failed = true }
        }
        func webView(_ view:WKWebView, decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
            let url = action.request.url
            decisionHandler(url?.isFileURL == true && url?.lastPathComponent == "tour.html" ? .allow : .cancel)
        }
        func webView(_ view:WKWebView,didFinish navigation:WKNavigation!) {
            state.sync(view)
            view.evaluateJavaScript("typeof window.setDuoDisplay === 'function' && window.openPodGuideVersion === 2") { result,_ in
                if result as? Bool == true { self.state.ready = true } else { self.state.failed = true }
            }
        }
        func webViewWebContentProcessDidTerminate(_ view:WKWebView) { state.failed = true }
        func webView(_ view:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { state.failed=true }
        func webView(_ view:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { state.failed=true }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context:Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let literal = String(decoding: (try? JSONEncoder().encode(language)) ?? Data(), as: UTF8.self)
        config.userContentController.addUserScript(WKUserScript(source:"window.tourLanguage = \(literal);", injectionTime:.atDocumentStart, forMainFrameOnly:true))
        config.allowsInlineMediaPlayback = true
        config.userContentController.add(context.coordinator,name:"tour")
        let view = WKWebView(frame:.zero,configuration:config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.navigationDelegate = context.coordinator
        view.scrollView.isScrollEnabled = false
        if let folder = Bundle.main.url(forResource:"Tour",withExtension:"bundle") {
            view.loadFileURL(folder.appendingPathComponent("tour.html"),allowingReadAccessTo:folder)
        } else {
            DispatchQueue.main.async { failed = true }
        }
        return view
    }
    func sync(_ view:WKWebView) {
        view.callAsyncJavaScript(
            "window.setDuoDisplay?.(false, dark, 'intro', phone)",
            arguments:["dark":dark,"phone":phone],
            in:nil, in:.page, completionHandler:nil
        )
    }
    func updateUIView(_ view:WKWebView,context:Context) {
        context.coordinator.state=self
        if !view.isLoading { sync(view) }
    }
    static func dismantleUIView(_ view:WKWebView,coordinator:Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName:"tour")
        view.stopLoading()
        view.evaluateJavaScript("window.stopTour?.()")
    }
}
