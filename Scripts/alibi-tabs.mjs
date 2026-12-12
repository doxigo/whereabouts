// Attach once to Alibi's existing native messaging port. No tab contents leave the browser.
export function forwardTabChanges(port, browser = chrome) {
    const changed = () => port.postMessage({tabChanged: true});
    const updated = (_id, change, tab) => {
        if (tab.active && (change.status === "loading" || change.url !== undefined)) changed();
    };
    const close = () => {
        browser.tabs.onActivated.removeListener(changed);
        browser.tabs.onUpdated.removeListener(updated);
        browser.windows.onFocusChanged.removeListener(changed);
        port.onDisconnect.removeListener(close);
    };
    browser.tabs.onActivated.addListener(changed);
    browser.tabs.onUpdated.addListener(updated);
    browser.windows.onFocusChanged.addListener(changed);
    port.onDisconnect.addListener(close);
    return close;
}
