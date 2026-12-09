// The packaged frontend publishes the current shell model and its commands.
// DOM access here is limited to WebKit-owned geometry, focus and modal stacking.
(() => {
    const bridge = window.webkit?.messageHandlers?.consoleShellV1;
    const trusted = () => window === window.top && location.origin === 'https://moonbit365.com' &&
        /^\/(cloud(?:\/|$)|device\/)/.test(location.pathname);
    if (!bridge || !trusted()) return;
    const anchor = name => document.querySelector('[data-ios-anchor="' + name + '"]');
    let model, dispatch, serialized, catalogJSON, catalog, token, path, refresh, overview = false;
    let panelToken, frame, mounted, glass, previousMenu, compactPane, hadChat, hadEditor;
    let failed = false, lastCatalog, lastUpdate, lastPanel, panelMode, panelFrame, pendingPanel, lastLoad, lastLogin;
    const owns = value => token && value === token && trusted() && path === location.pathname;
    const dialogs = () => Array.from(document.querySelectorAll('dialog[open]'));
    function visiblePanel() {
        const panel = model?.panel;
        if (!panel || !mobile.nativeMenu) return null;
        const open = dialogs();
        return open.some(d => d.matches(':modal') && d.dataset.iosAnchor === panel.surface) &&
            open.every(d => d.dataset.iosAnchor === panel.surface ||
                (panel.surface === 'skillDetail' && d.dataset.iosAnchor === 'skills')) ? panel : null;
    }
    function avatar(src) {
        if (!src || !URL.canParse(src, location.href)) return null;
        const url = new URL(src, location.href);
        return url.protocol === 'https:' && !url.username && !url.password ? url.href : null;
    }
    function perform(key, group, id = '') {
        if (group === 'panel' || group === 'skills') {
            if (!owns(token) || !panelToken || key !== panelToken) return false;
            const panel = visiblePanel();
            if (!panel || (panel.surface === 'settings') !== (group === 'panel')) return false;
        } else if (!owns(key) || dialogs().length || !model.catalog || (group === 'header' && !model.route.compact)) return false;
        if (group === 'importCloud' || (group === 'tool' && id === 'skills')) anchor('menu')?.focus({preventScroll: true});
        const handled = dispatch(group, id);
        if (handled && (group === 'panel' || (group === 'tool' && id === 'settings'))) {
            if (group === 'tool' || id === 'overview') overview = true;
            else if (id.startsWith('section/')) overview = false;
            schedule();
        }
        return handled;
    }
    function finishRefresh() {
        const pending = refresh;
        refresh = null;
        pending?.finish();
    }
    function refreshDevices(key) {
        if (!owns(key) || !model.catalog) return false;
        if (refresh) return refresh.promise;
        const generation = model.refreshGeneration;
        let finish;
        const promise = new Promise(resolve => { finish = resolve; });
        refresh = {promise, finish, generation, observed: model.refreshing};
        if (!model.refreshing && !perform(key, 'refresh')) finishRefresh();
        return promise;
    }
    window.consoleShellV1 = {
        present(navigation, json, commands) {
            if (failed || !trusted()) return;
            dispatch = commands;
            if (json === serialized && catalogJSON === navigation && path === location.pathname) return;
            const next = JSON.parse(json);
            if (navigation !== catalogJSON) {
                catalogJSON = navigation;
                catalog = JSON.parse(navigation);
                if (catalog) catalog.avatar = avatar(catalog.avatar);
            }
            next.catalog = catalog;
            if (next.panel?.surface === 'settings') next.panel.data.identity.avatar = avatar(next.panel.data.identity.avatar);
            const newOwner = !token || model.account !== next.account || path !== location.pathname;
            if (newOwner || model?.panel?.surface !== next.panel?.surface) panelToken = next.panel ? crypto.randomUUID() : null;
            if (newOwner) {
                finishRefresh();
                token = crypto.randomUUID();
                path = location.pathname;
                overview = false;
            } else if (refresh) {
                refresh.observed ||= next.refreshing;
                if (!next.refreshing && (refresh.observed || next.refreshGeneration !== refresh.generation)) finishRefresh();
            }
            if (model?.panel?.surface === 'settings' && next.panel?.surface !== 'settings') overview = false;
            model = next;
            serialized = json;
            schedule();
        },
        crashed() {
            failed = true;
            finishRefresh();
            token = null;
            model = {catalog: null, header: [], panel: null, route: {ready: true, login: false, chat: false}};
            schedule();
        },
        perform, refresh: refreshDevices,
        transferKeyboard(moving, visible) { glass?.keyboard(moving, visible); },
        glassPrepared(id, available) { return glass?.prepared(id, available) ?? false; },
        jumpLatest(key) { return !!glass?.canJump() && perform(key, 'transcript', 'latest'); },
        openNavigation() {
            if (!owns(token) || !model.catalog || !model.route.menu || dialogs().length) return false;
            bridge.postMessage({event: 'open', data: {...model.catalog, token}});
            return true;
        }
    };
    function syncPanel(theme) {
        const panel = visiblePanel();
        const isSkill = name => name === 'skills' || name === 'skillDetail';
        // The list and detail share one native toolbar. Their model update and
        // WebKit's two modal operations may land on different frames.
        if (!panel && (panelMode === 'list' || panelMode === 'detail')) {
            const open = dialogs();
            if (open.every(d => isSkill(d.dataset.iosAnchor)) &&
                (isSkill(model.panel?.surface) || (!model.panel && open.length))) return;
        }
        let data = null, mode = null;
        if (panel) {
            data = {...panel.data, theme, token: panelToken};
            if (panel.surface === 'settings') {
                data.overview = overview;
                data.canvas = consoleColorChannels(getComputedStyle(anchor('settings')).backgroundColor);
                mode = data.hosted && !overview ? 'toolbar' : 'settings';
            } else mode = data.detail ? 'detail' : 'list';
        }
        const message = {event: 'panel', mode, data};
        const key = JSON.stringify(message);
        if (key === lastPanel) return;
        lastPanel = key;
        const root = document.documentElement;
        if (mode === 'list' || mode === 'detail') root.dataset.iosSkillsBar = mode;
        else delete root.dataset.iosSkillsBar;
        root.toggleAttribute('data-ios-settings-bar', mode === 'toolbar');
        pendingPanel = message;
        if (!panelFrame) {
            if (panelMode && panelMode !== mode) panelFrame = requestAnimationFrame(() => {
                panelFrame = 0;
                bridge.postMessage(pendingPanel);
            });
            else bridge.postMessage(message);
        }
        panelMode = mode;
    }
    function render() {
        if (!mounted || !model || !trusted()) return;
        const root = document.documentElement;
        const route = model.route;
        const inline = !route.ready && hadChat && route.inline;
        root.toggleAttribute('data-ios-inline-loading', !!inline);
        root.toggleAttribute('data-ios-pending-editor', !!(inline && hadEditor));
        const button = model.catalog && route.menu ? anchor('menu') : null;
        const pane = mobile.nativeMenu && button && (route.compact || inline) ? anchor('content') : null;
        if (pane !== compactPane) {
            compactPane?.removeAttribute('data-ios-chat-header');
            pane?.setAttribute('data-ios-chat-header', '');
            compactPane = pane;
        }
        const open = dialogs();
        const covered = !!pane && open.length === 1 && open[0].matches(':modal') &&
            !['settings', 'skills', 'skillDetail'].includes(open[0].dataset.iosAnchor);
        root.toggleAttribute('data-ios-chat-dialog', covered);
        const behindWeb = covered && mobile.hostedGlass;
        root.toggleAttribute('data-ios-covered-menu', behindWeb);
        const rect = button?.getBoundingClientRect();
        const reachable = !!rect && rect.width > 0 && button.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2));
        const canSwipe = reachable && !behindWeb && !open.length;
        const native = mobile.nativeMenu && (reachable || behindWeb) && consoleViewportFits() &&
            (behindWeb || (!visualViewport?.offsetTop && !visualViewport?.offsetLeft)) ? button : null;
        if (previousMenu && previousMenu !== native) {
            previousMenu.removeAttribute('data-ios-native-menu');
            previousMenu.removeAttribute('aria-hidden');
            previousMenu.removeAttribute('tabindex');
        }
        if (native && (!native.hasAttribute('data-ios-native-menu') || native.getAttribute('aria-hidden') !== 'true' || native.tabIndex !== -1)) {
            native.dataset.iosNativeMenu = '';
            native.setAttribute('aria-hidden', 'true');
            native.tabIndex = -1;
        }
        previousMenu = native;
        const menu = native ? {x: rect.x, y: rect.y, size: rect.width, covered: behindWeb} : null;
        const theme = root.dataset.theme || 'system';
        const canvas = (pane && consoleColorChannels(getComputedStyle(pane, '::before').color)) ??
            consoleColorChannels(getComputedStyle(root).backgroundColor) ?? consoleColorChannels(getComputedStyle(document.body).backgroundColor);
        const placement = {menu, theme, canvas,
            dialogDim: covered ? parseFloat(getComputedStyle(root).getPropertyValue('--ios-dialog-dim')) / 100 : null,
            commands: canSwipe && pane ? model.header : [], canSwipe};
        const key = JSON.stringify([token, placement]);
        if (key !== lastUpdate || model.catalog !== lastCatalog) {
            lastUpdate = key;
            lastCatalog = model.catalog;
            bridge.postMessage({event: 'update', data: model.catalog && {...model.catalog, token}, ...placement});
        }
        syncPanel(theme);
        glass?.update();
        if (route.login !== lastLogin) { lastLogin = route.login; bridge.postMessage({event: 'login', visible: route.login}); }
        if (route.ready) { hadChat = !!pane; hadEditor = route.editor && hadChat; }
        const message = {event: route.ready ? 'ready' : 'loading', inline: !!inline, chat: route.chat,
            unavailable: route.unavailable, href: location.href};
        const load = JSON.stringify(message);
        if (load !== lastLoad) {
            lastLoad = load;
            if (!route.ready) bridge.postMessage(message);
            else requestAnimationFrame(() => requestAnimationFrame(() => {
                if (lastLoad === load && message.href === location.href && model.route.ready) bridge.postMessage(message);
            }));
        }
    }
    function schedule() {
        if (!frame) frame = requestAnimationFrame(() => { frame = 0; render(); });
    }
    function mount() {
        const style = document.createElement('style');
        style.textContent = mobile.style;
        document.head.append(style);
        mounted = true;
        if (mobile.hostedGlass) glass = installHostedGlass(bridge, () => ({route: model?.route, owner: token}));
        // Only layout can change without a frontend publication (e.g. a covering overlay).
        new MutationObserver(records => {
            if (records.some(r => r.type === 'childList' || r.attributeName !== 'style' ||
                r.target.getAttribute('style') !== r.oldValue)) schedule();
        }).observe(document.documentElement, {subtree: true, childList: true, attributes: true, attributeOldValue: true,
            attributeFilter: ['style', 'open', 'hidden', 'class', 'data-theme']});
        // WebKit may finish restoring focus and hit testing one paint after a modal closes.
        document.addEventListener('toggle', () => { schedule(); requestAnimationFrame(schedule); }, true);
        for (const event of ['transitionend', 'transitioncancel', 'animationend', 'animationcancel'])
            document.addEventListener(event, schedule, true);
        window.addEventListener('resize', schedule);
        window.visualViewport?.addEventListener('resize', schedule);
        window.visualViewport?.addEventListener('scroll', schedule);
        matchMedia('(prefers-color-scheme: dark)').addEventListener('change', schedule);
        schedule();
    }
    window.addEventListener('pagehide', finishRefresh);
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', mount, {once: true});
    else mount();
})();
