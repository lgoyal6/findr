const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

function page(connect) {
    const listeners = new Map();
    const timers = new Map();
    const messages = [];
    const notifications = [];
    let nextTimer = 0;
    let nextID = 0;
    let nativeClicks = 0;
    const window = {
        addEventListener(type, listener) {
            const handlers = listeners.get(type) || [];
            handlers.push(listener);
            listeners.set(type, handlers);
        },
        postMessage(data) { messages.push(data); },
    };
    class Input {
        constructor() { this.type = 'file'; this.accept = ''; this.multiple = false; }
        click() { nativeClicks += 1; }
        showPicker() { nativeClicks += 1; }
        set files(value) { this.selectedFiles = value; }
        dispatchEvent() {}
    }
    const element = () => ({
        style: {}, children: [],
        append(...children) { this.children.push(...children); },
        attachShadow() { this.shadow = element(); return this.shadow; },
        remove() { this.removed = true; },
    });
    const context = vm.createContext({
        window, HTMLInputElement: Input,
        navigator: { userActivation: { isActive: true } },
        crypto: { randomUUID: () => String(++nextID) },
        document: {
            addEventListener() {}, createElement: element,
            documentElement: { append: (host) => notifications.push(host) },
        },
        setTimeout(callback) { timers.set(++nextTimer, callback); return nextTimer; },
        clearTimeout(id) { timers.delete(id); },
        chrome: { runtime: { connect } },
        Event: class {},
    });
    function load(file) {
        vm.runInContext(fs.readFileSync(path.join(__dirname, '..', file), 'utf8'), context);
    }
    load('picker.js');
    if (connect) load('content.js');
    const deliver = (data) => {
        for (const listener of listeners.get('message') || []) listener({ source: window, data });
    };
    return {
        input: new Input(), messages, notifications, context,
        get nativeClicks() { return nativeClicks; },
        flush() { while (messages.length) deliver(messages.shift()); },
        result(id, action) { deliver({ channel: 'leaf-upload-result', id, action }); },
        expire() {
            const callbacks = [...timers.values()];
            timers.clear();
            callbacks.forEach(callback => callback());
        },
        errorText() { return notifications.at(-1)?.shadow.children[0].children[0].textContent; },
    };
}

test('a missing extension connection reports recovery and allows another attempt', () => {
    const p = page();
    p.input.click();
    assert.equal(p.messages.length, 1);
    p.expire();
    assert.match(p.errorText(), /reload/i);
    p.input.click();
    assert.equal(p.messages.length, 2, 'a stale request must not permanently block Attach');
    assert.equal(p.nativeClicks, 0, 'connection failures must not automatically open Finder');
});

test('an invalidated extension context reports recovery instead of throwing', () => {
    const p = page(() => { throw new Error('Extension context invalidated.'); });
    p.input.click();
    assert.doesNotThrow(() => p.flush());
    assert.match(p.errorText(), /reload/i);
    p.input.click();
    p.flush();
    assert.equal(p.notifications.length, 2);
});

test('an acknowledged chooser stays open beyond the connection timeout', () => {
    let disconnect;
    const p = page(() => ({
        onMessage: { addListener() {} },
        onDisconnect: { addListener(listener) { disconnect = listener; } },
        postMessage() {}, disconnect() {},
    }));
    p.input.click();
    p.flush();
    p.expire();
    assert.equal(p.notifications.length, 0, 'a healthy chooser must not time out while choosing');
    disconnect();
    p.flush();
    assert.match(p.errorText(), /reload/i);
});

test('a cancelled request releases the next Attach click', () => {
    const p = page();
    p.input.click();
    p.result(p.messages[0].id, 'cancel');
    p.expire();
    assert.equal(p.notifications.length, 0);
    p.input.showPicker();
    assert.equal(p.messages.length, 2);
    assert.equal(p.nativeClicks, 0);
});

test('Finder is opened only when its recovery button is clicked', () => {
    const p = page();
    p.input.click();
    p.expire();
    assert.equal(p.nativeClicks, 0);
    const fallback = p.notifications.at(-1)?.shadow.children[0].children[1];
    assert.ok(fallback, 'the user must have a working native-picker recovery option');
    fallback.onclick();
    assert.equal(p.nativeClicks, 1);
});
