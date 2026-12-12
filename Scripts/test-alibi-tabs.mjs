import assert from "node:assert/strict";
import {forwardTabChanges} from "./alibi-tabs.mjs";

function event() {
    const handlers = new Set();
    return {
        addListener: fn => handlers.add(fn),
        removeListener: fn => handlers.delete(fn),
        emit: (...args) => handlers.forEach(fn => fn(...args))
    };
}

const messages = [];
const port = {postMessage: value => messages.push(value), onDisconnect: event()};
const tabs = {onActivated: event(), onUpdated: event()};
const windows = {onFocusChanged: event()};
forwardTabChanges(port, {tabs, windows});
tabs.onUpdated.emit(1, {url: "https://private.example/"}, {active: false});
tabs.onUpdated.emit(1, {title: "Private"}, {active: true});
tabs.onUpdated.emit(1, {url: "https://private.example/"}, {active: true});
tabs.onActivated.emit({tabId: 2});
windows.onFocusChanged.emit(3);
port.onDisconnect.emit();
tabs.onActivated.emit({tabId: 4});
assert.deepEqual(messages, Array(3).fill({tabChanged: true}));
