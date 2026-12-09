import SwiftUI
import WebKit

@MainActor final class ConsoleNavigation: NSObject, WKScriptMessageHandler, UIGestureRecognizerDelegate {
    private weak var parent: ConsoleController?
    private weak var web: WKWebView?
    private var menuButton: UIButton?
    private var menuBounds: CGRect?
    private var headerCommands: [[String: String]] = []
    private var headerToken: String?
    private var hostedGlass: ConsoleHostedGlass?
    private var pageCanvas: UIColor?
    private var underPage: UIColor?
    private var menuCovered = false
    private var settings: UIHostingController<ConsoleSettingsScreen>?
    private let settingsViewport = UIView()
    private var skillsBar: UIHostingController<ConsoleSkillsBar>?
    private var settingsCoversPage: Bool { settings?.rootView.page.showsWebContent == false }
    private var welcome: UIHostingController<WelcomeScreen>?
    private var drawer: SidebarDrawer?
    private weak var edgeDrawer: SidebarDrawer?
    private lazy var edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(panFromEdge(_:)))
    private var model: NavigationModel?
    private var cloudChats: [ConsoleCloudChat] = []
    private var acting = false

    func attach(to parent: ConsoleController, web: WKWebView) {
        self.parent = parent
        self.web = web
        if let container = web.superview {
            let button = ConsoleMenuButton(action: UIAction { [weak self] _ in self?.openNavigation() })
            container.addSubview(button)
            menuButton = button
        }
        if #available(iOS 26.0, *), let container = web.superview {
            hostedGlass = ConsoleHostedGlass(web: web, container: container)
        }
        edge.edges = .left
        edge.delegate = self
        edge.isEnabled = false
        parent.view.addGestureRecognizer(edge)
        NotificationCenter.default.addObserver(self, selector: #selector(updateTransparency),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        web.registerForTraitChanges([UITraitAccessibilityContrast.self], target: self, action: #selector(updateTransparency))
        guard let url = Bundle.main.url(forResource: "ConsoleNavigation", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let cssURL = Bundle.main.url(forResource: "ConsoleMobile", withExtension: "css"),
              let css = try? String(contentsOf: cssURL, encoding: .utf8),
              let surfacesURL = Bundle.main.url(forResource: "ConsoleSurfaces", withExtension: "js"),
              let surfaces = try? String(contentsOf: surfacesURL, encoding: .utf8),
              let composerURL = Bundle.main.url(forResource: "ConsoleComposer", withExtension: "js"),
              let composer = try? String(contentsOf: composerURL, encoding: .utf8),
              let options = try? JSONSerialization.data(withJSONObject: ["style": css, "nativeMenu": menuButton != nil,
                  "hostedGlass": hostedGlass != nil]) else { return }
        let script = "((mobile) => {\n" + surfaces + "\n" + source + "\n})(" + String(decoding: options, as: UTF8.self) + ");"
        let scripts = web.configuration.userContentController
        scripts.add(self, contentWorld: .page, name: "consoleShellV1")
        scripts.add(self, contentWorld: .page, name: "consoleCloudHistoryV1")
        if parent.composer.web === web {
            scripts.add(self, contentWorld: .page, name: "consoleComposerV1")
            scripts.addUserScript(WKUserScript(source: composer, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        scripts.addScriptMessageHandler(self, contentWorld: .page, name: "consoleHistoryCache")
        scripts.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === web, parent?.awaitingDocumentCommit == false,
              Console.isPage(message.frameInfo.request.url), let page = web?.url, Console.isPage(page) else { return }
        if message.name == "consoleCloudHistoryV1" {
            guard let rows = message.body as? [[String: Any]],
                  let json = try? JSONSerialization.data(withJSONObject: rows),
                  let chats = try? JSONDecoder().decode([ConsoleCloudChat].self, from: json) else { return }
            cloudChats = chats
            model?.cloudChats = chats
            return
        }
        guard let body = message.body as? [String: Any], let event = body["event"] as? String else { return }
        if message.name == "consoleComposerV1" {
            if event == "state" {
                if body["data"] is NSNull { parent?.setComposer(nil) }
                else if let data = body["data"] as? [String: Any],
                        let json = try? JSONSerialization.data(withJSONObject: data),
                        let state = try? JSONDecoder().decode(ConsoleComposer.State.self, from: json) {
                    parent?.setComposer(state)
                }
            } else if event == "focus", let token = body["token"] as? String {
                parent?.composer.revealEnd(token: token)
            }
            return
        }
        if event == "ready" || event == "loading" {
            guard let href = body["href"] as? String, let rendered = URL(string: href),
                  Console.isPage(rendered), rendered.path(percentEncoded: true) == page.path(percentEncoded: true) else { return }
            if event == "ready" {
                updateTransparency()
                parent?.consoleDidRenderPage(page, unavailable: body["unavailable"] as? String, chat: body["chat"] as? Bool == true)
            } else {
                parent?.showLoading(for: page, inline: body["inline"] as? Bool == true)
            }
            return
        }
        if event == "login", let visible = body["visible"] as? Bool {
            if visible { parent?.retireAccountIfSignedOut() }
            showWelcome(visible)
            return
        }
        if event == "transferBackdrop" {
            hostedGlass?.captureBackdrop(for: body["token"] as? String)
            return
        }
        if event == "glass", let hostedGlass {
            let data = (body["data"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            hostedGlass.update(data.flatMap { try? JSONDecoder().decode(ConsoleHostedGlass.Placement.self, from: $0) })
            updateWebBacking()
            return
        }
        if event == "panel" {
            let data = (body["data"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            switch body["mode"] as? String {
            case "settings", "toolbar":
                showSettings(data.flatMap { try? JSONDecoder().decode(ConsoleSettings.self, from: $0) })
                showSkillsBar(nil)
            case "list", "detail":
                showSkillsBar(data.flatMap { try? JSONDecoder().decode(ConsoleSkillsBar.Page.self, from: $0) })
                showSettings(nil)
            default:
                showSettings(nil)
                showSkillsBar(nil)
            }
            return
        }
        guard event == "open" || event == "update" else { return }
        if event == "update" {
            switch body["theme"] as? String {
            case "dark": web?.overrideUserInterfaceStyle = .dark
            case "light": web?.overrideUserInterfaceStyle = .light
            default: web?.overrideUserInterfaceStyle = .unspecified
            }
            if let rgb = body["canvas"] as? [CGFloat], rgb.count == 3 {
                pageCanvas = UIColor(red: rgb[0]/255, green: rgb[1]/255, blue: rgb[2]/255, alpha: 1)
            } else { pageCanvas = nil }
            parent?.composer.setAppearance(web?.overrideUserInterfaceStyle ?? .unspecified)
            parent?.setPageCanvas(pageCanvas, dialogDim: body["dialogDim"] as? CGFloat)
            menuCovered = (body["menu"] as? [String: Any])?["covered"] as? Bool == true
            updateWebBacking()
        }
        guard let data = body["data"] as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: data),
              let catalog = try? JSONDecoder().decode(ConsoleCatalog.self, from: json) else {
            resetCatalog(dismissDrawer: !acting)
            if event == "open", let data = body["data"] as? [String: Any], let token = data["token"] as? String {
                perform(.web("webSidebar", nil, token))
            }
            return
        }
        if let model, model.catalog.token == catalog.token { model.catalog = catalog }
        else {
            if !acting { drawer?.settle(open: false, animated: false) }
            model = NavigationModel(catalog, cloudChats: cloudChats, openCloudChat: { [weak self] id in
                self?.perform(.cloudChat(id))
            }) { [weak web = self.web, token = catalog.token] in
                _ = try? await web?.callAsyncJavaScript("return await window.consoleShellV1?.refresh(token)",
                    arguments: ["token": token], in: nil, contentWorld: .page)
            }
        }
        if event == "open" {
            openNavigation()
            return
        }
        edge.isEnabled = body["canSwipe"] as? Bool == true
        if let menuButton {
            let commands = body["commands"] as? [[String: String]] ?? []
            if commands != headerCommands || headerToken != catalog.token {
                headerCommands = commands
                headerToken = catalog.token
                let actions = commands.compactMap { item -> UIAction? in
                    guard let id = item["id"], let title = item["title"] else { return nil }
                    return UIAction(title: title) { [weak self, token = catalog.token] _ in
                        self?.perform(.web("header", id, token))
                    }
                }
                menuButton.menu = actions.isEmpty ? nil : UIMenu(children: actions)
                menuButton.accessibilityHint = actions.isEmpty ? nil : String(localized: "Touch and hold for conversation actions.")
            }
            if let frame = body["menu"] as? [String: Any], let x = frame["x"] as? CGFloat,
               let y = frame["y"] as? CGFloat, let size = frame["size"] as? CGFloat {
                menuBounds = CGRect(x: x, y: y, width: size, height: size)
                let covered = frame["covered"] as? Bool == true
                if menuButton.isUserInteractionEnabled == covered, let web, let container = web.superview {
                    // Let WebKit draw the modal scrim over the actual glass button.
                    if covered { container.insertSubview(menuButton, belowSubview: web) }
                    else { container.insertSubview(menuButton, aboveSubview: web) }
                    menuButton.isUserInteractionEnabled = !covered
                    menuButton.isAccessibilityElement = !covered
                }
                switch body["theme"] as? String {
                case "dark": menuButton.overrideUserInterfaceStyle = .dark
                case "light": menuButton.overrideUserInterfaceStyle = .light
                default: menuButton.overrideUserInterfaceStyle = .unspecified
                }
            } else { menuBounds = nil }
            layoutControls()
        }
        if !acting && !edge.isEnabled && menuBounds == nil { drawer?.settle(open: false) }
    }

    func layoutControls() {
        guard let web else { return }
        hostedGlass?.layout()
        if let skillsBar, let parent {
            let frame = parent.view.safeAreaLayoutGuide.layoutFrame
            skillsBar.view.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: skillsBar.rootView.page.height)
        }
        if let host = settings, let view = parent?.view {
            // Only the toolbar intercepts touches over a hosted editor. Keep the
            // NavigationStack at screen size throughout its push and pop animations.
            var visible = view.bounds
            if host.rootView.page.showsWebContent { visible.size.height = view.safeAreaInsets.top + 56 }
            settingsViewport.frame = visible
            host.view.frame = view.bounds
        }
        let inset = web.scrollView.adjustedContentInset
        menuButton?.isHidden = menuBounds == nil
        if let menuBounds {
            menuButton?.frame = web.convert(menuBounds.offsetBy(dx: inset.left, dy: inset.top), to: menuButton?.superview)
        }
    }

    private func updateWebBacking() {
        guard #available(iOS 26.0, *), let web else { return }
        parent?.hostedGlassCanvas = hostedGlass?.canvasColor
        let transparent = menuCovered || hostedGlass?.needsTransparentWeb == true
        let fill: UIColor? = transparent ? .clear : pageCanvas
        guard underPage != fill else { return }
        underPage = fill
        web.underPageBackgroundColor = fill
    }

    func updateTransferKeyboard(moving: Bool, visible: Bool) {
        guard hostedGlass != nil, let web, Console.isPage(web.url) else { return }
        web.callAsyncJavaScript("window.consoleShellV1?.transferKeyboard(moving, visible)",
            arguments: ["moving": moving, "visible": visible], in: nil, in: .page, completionHandler: nil)
    }

    private func showSkillsBar(_ page: ConsoleSkillsBar.Page?) {
        guard let parent else { return }
        guard let page else {
            guard let skillsBar else { return }
            skillsBar.willMove(toParent: nil)
            skillsBar.view.removeFromSuperview()
            skillsBar.removeFromParent()
            self.skillsBar = nil
            return
        }
        let bar = ConsoleSkillsBar(page: page) { [weak self] id in
            self?.web?.callAsyncJavaScript("return window.consoleShellV1?.perform(token, 'skills', id)", arguments: ["id": id, "token": page.token],
                in: nil, in: .page, completionHandler: nil)
        }
        if let skillsBar {
            skillsBar.rootView = bar
        } else {
            let host = UIHostingController(rootView: bar)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            parent.addChild(host)
            parent.view.insertSubview(host.view, aboveSubview: parent.conversationView)
            host.didMove(toParent: parent)
            skillsBar = host
        }
        skillsBar?.overrideUserInterfaceStyle = page.theme == "dark" ? .dark : page.theme == "light" ? .light : .unspecified
        layoutControls()
    }

    private func showSettings(_ page: ConsoleSettings?) {
        guard let parent else { return }
        guard let page else {
            guard let settings else { return }
            settings.willMove(toParent: nil)
            settings.view.removeFromSuperview()
            settings.removeFromParent()
            settingsViewport.removeFromSuperview()
            self.settings = nil
            parent.conversationView.accessibilityElementsHidden = drawer != nil || welcome != nil
            return
        }
        let screen = ConsoleSettingsScreen(page: page, overview: { [weak self] in
            self?.settingsAction("overview", page: page)
        }, perform: { [weak self] id in self?.settingsAction(id, page: page) })
        if let settings {
            settings.rootView = screen
        } else {
            let host = UIHostingController(rootView: screen)
            host.view.backgroundColor = .clear
            parent.addChild(host)
            settingsViewport.clipsToBounds = true
            parent.view.insertSubview(settingsViewport, aboveSubview: parent.conversationView)
            settingsViewport.addSubview(host.view)
            host.didMove(toParent: parent)
            settings = host
            if drawer == nil { UIAccessibility.post(notification: .screenChanged, argument: host.view) }
        }
        layoutControls()
        settings?.view.accessibilityViewIsModal = !page.showsWebContent
        parent.conversationView.accessibilityElementsHidden = !page.showsWebContent || drawer != nil || welcome != nil
        settings?.overrideUserInterfaceStyle = page.theme == "dark" ? .dark : page.theme == "light" ? .light : .unspecified
    }

    private func settingsAction(_ id: String, page: ConsoleSettings) {
        guard let web else { return }
        let link = page.rows.lazy.flatMap(\.controls).first { $0.id == id && $0.kind == "link" }?.url
        web.callAsyncJavaScript("return window.consoleShellV1?.perform(token, 'panel', id)",
            arguments: ["token": page.token, "id": id], in: nil, in: .page) { [weak parent] result in
            if case .success(let handled) = result, handled as? Bool == true, let link,
               ["https", "http"].contains(link.scheme?.lowercased()), link.host != nil {
                parent?.openExternalURL(link)
            }
        }
    }

    func reset() {
        cloudChats = []
        hostedGlass?.update(nil)
        parent?.setComposer(nil)
        parent?.setPageCanvas(nil)
        pageCanvas = nil
        menuCovered = false
        updateWebBacking()
        showSkillsBar(nil)
        showSettings(nil)
        resetCatalog()
        showWelcome(false)
    }

    @objc private func updateTransparency() {
        guard let web, Console.isPage(web.url) else { return }
        let opaque = UIAccessibility.isReduceTransparencyEnabled || web.traitCollection.accessibilityContrast == .high
        web.callAsyncJavaScript("document.documentElement.toggleAttribute('data-ios-opaque', opaque)",
            arguments: ["opaque": opaque], in: nil, in: .page,
            completionHandler: nil)
    }

    func showWelcome(_ visible: Bool) {
        guard let parent else { return }
        if !visible {
            welcome?.willMove(toParent: nil)
            welcome?.view.removeFromSuperview()
            welcome?.removeFromParent()
            welcome = nil
            parent.conversationView.accessibilityElementsHidden = drawer != nil || settingsCoversPage
        } else if welcome == nil {
            resetCatalog()
            let host = UIHostingController(rootView: WelcomeScreen { [weak parent] method in parent?.beginSignIn(method: method) })
            parent.addChild(host)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            parent.view.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
                host.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor)
            ])
            host.didMove(toParent: parent)
            welcome = host
            parent.conversationView.accessibilityElementsHidden = true
            UIAccessibility.post(notification: .screenChanged, argument: host.view)
        }
    }

    private func resetCatalog(dismissDrawer: Bool = true) {
        model = nil
        menuBounds = nil
        menuButton?.isHidden = true
        edge.isEnabled = false
        if dismissDrawer { drawer?.settle(open: false, animated: false) }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        drawer == nil && welcome == nil && parent?.presentedViewController == nil && model != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === edge, let web, let otherView = other.view else { return false }
        // Give a drag starting on the left edge to the sidebar. WebKit keeps
        // its other gestures, including navigation from the opposite edge.
        return other is UIPanGestureRecognizer && otherView.isDescendant(of: web)
    }

    @objc private func panFromEdge(_ gesture: UIScreenEdgePanGestureRecognizer) {
        let distance = gesture.translation(in: parent?.view).x
        switch gesture.state {
        case .began:
            edgeDrawer = openDrawer()
            edgeDrawer?.track(openingDistance: distance)
        case .changed: edgeDrawer?.track(openingDistance: distance)
        case .ended, .cancelled, .failed:
            edgeDrawer?.finishOpening(gesture)
            edgeDrawer = nil
        default: break
        }
    }

    private func openNavigation() {
        guard let drawer = openDrawer() else { return }
        if model?.catalog.inWorkspace == true {
            drawer.showWorkspaces()
        }
        drawer.settle(open: true)
    }

    private func openDrawer() -> SidebarDrawer? {
        guard let parent, let web, let model, parent.presentedViewController == nil,
              drawer == nil, welcome == nil else { return nil }
        parent.view.endEditing(true)
        let host = SidebarDrawer(model: model, conversation: parent.conversationView, perform: { [weak self, token = model.catalog.token] action, id in
            self?.perform(.web(action, id, token))
        }) { [weak self] in
            guard let self, let drawer else { return }
            drawer.willMove(toParent: nil)
            drawer.view.removeFromSuperview()
            drawer.removeFromParent()
            self.drawer = nil
            self.parent?.conversationView.accessibilityElementsHidden = self.welcome != nil || self.settingsCoversPage
            let target: UIView? = self.settings?.view ?? self.skillsBar?.view ??
                (self.menuButton?.isHidden == false ? self.menuButton : web)
            UIAccessibility.post(notification: .screenChanged, argument: target)
        }
        host.overrideUserInterfaceStyle = menuButton?.overrideUserInterfaceStyle ?? .unspecified
        drawer = host
        parent.addChild(host)
        host.view.frame = parent.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        parent.conversationView.accessibilityElementsHidden = true
        return host
    }

    private enum DrawerAction {
        case cloudChat(ConsoleCloudChat.ID)
        case web(String, String?, String)
    }

    private func perform(_ action: DrawerAction) {
        guard !acting, let web, Console.isPage(web.url) else { return }
        acting = true
        let source = drawer
        let command: String
        var arguments: [String: Any]
        let closesDrawer: Bool
        switch action {
        case let .cloudChat(id):
            command = "window.consoleCloudHistoryV1?.open(account, session)"
            arguments = ["account": id.account, "session": id.session]
            closesDrawer = source != nil
        case let .web(name, id, token):
            command = "window.consoleShellV1?.perform(token, action, id)"
            arguments = ["action": name, "id": id ?? "", "token": token]
            closesDrawer = source != nil && name != "more" && name != "retry"
        }
        arguments["closesDrawer"] = closesDrawer
        if closesDrawer { source?.holdConversation() }
        Task {
            defer { acting = false }
            let result = try? await web.callAsyncJavaScript(
                """
                const handled = \(command) ?? false;
                if (handled && closesDrawer) {
                    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
                }
                return handled;
                """,
                arguments: arguments, in: nil, contentWorld: .page)
            guard source === drawer else { return }
            if result as? Bool == true {
                if closesDrawer { source?.settle(open: false) }
            } else if let drawer, drawer.presentedViewController == nil {
                drawer.releaseConversation()
                let alert = UIAlertController(title: String(localized: "This item is no longer available."), message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
                drawer.present(alert, animated: true)
            }
        }
    }
}

extension ConsoleNavigation: WKScriptMessageHandlerWithReply {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let parent, !parent.awaitingDocumentCommit, message.webView === web, message.frameInfo.isMainFrame,
              Console.isPage(message.frameInfo.request.url), Console.isPage(web?.url),
              let request = message.body as? [String: Any] else {
            replyHandler(nil, "Unavailable")
            return
        }
        Task {
            do { replyHandler(try await parent.historyCache(request), nil) }
            catch { replyHandler(nil, error.localizedDescription) }
        }
    }
}
