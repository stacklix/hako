// Runs in an empty web view. Only the disposable worker receives model code.
// The parent owns the original responses, inert DOM queries and native tools.
const policy = document.createElement("meta");
policy.httpEquiv = "Content-Security-Policy";
policy.content = "default-src 'none'; worker-src blob:; connect-src 'none'; script-src 'none'; base-uri 'none'; form-action 'none'";
document.head.appendChild(policy);

const bootstrap = function () {
    "use strict";
    const send = self.postMessage.bind(self);
    for (const key of ["fetch","XMLHttpRequest","WebSocket","WebTransport","EventSource","importScripts","Worker","SharedWorker","BroadcastChannel","indexedDB","caches"]) {
        Object.defineProperty(self, key, {value: undefined, configurable: false});
    }
    let pending, started = false;
    const call = (op, arg = "", ms = 0, source) => new Promise((resolve, reject) => {
        if (pending) return reject(new Error("Await the preceding operation"));
        pending = {resolve, reject};
        send({op, arg, ms, source});
    });
    self.onmessage = async ({data}) => {
        if (started) {
            const p = pending;
            pending = null;
            if (p) data.error ? p.reject(new Error(data.error)) : p.resolve(data.value);
            return;
        }
        started = true;
        const {url, html} = data;
        const query = (css, source = html) => call("query", css, 0, source);
        const fetch = async (address = url) => {
            const text = await call("fetch", address);
            return {ok: true, text: async () => text, json: async () => JSON.parse(text)};
        };
        const browser = {
            open: (address = url) => call("open", address),
            waitFor: (selector, ms = 5000) => call("waitFor", selector, ms),
            scroll: () => call("scroll"),
            html: (selector = "") => call("html", selector)
        };
        try {
            if (url) {
                send({result: await extract(html, url, query, fetch, browser)});
            } else {
                send({result: await extract()});
            }
        } catch (error) {
            send({failure: error?.name === "TypeError" ? "type" : "runtime"});
        }
    };
};

// No article selectors or content heuristics. An untrusted script can only
// query the original documents and fragments obtained from them.
const sources = new Set([html]), fragments = new Set(), values = new Set();
const compact = s => s.replace(/\s+/g, " ").trim();
let queries = 0, bytesLeft = 16000000;
function queryDOM(css, source) {
    if (++queries > 32 || css.length > 512 || !(sources.has(source) || fragments.has(source))) throw Error();
    const template = document.createElement("template");
    template.innerHTML = source;
    const nodes = template.content.querySelectorAll(css);
    if (nodes.length > 4000) throw Error();
    const rows = [];
    for (const node of nodes) {
        const row = {tag: node.localName, text: node.textContent, html: node.outerHTML,
                     attrs: Object.fromEntries(Array.from(node.attributes, a => [a.name, a.value]))};
        bytesLeft -= row.html.length + row.text.length;
        if (bytesLeft < 0) throw Error();
        fragments.add(row.html);
        values.add(compact(row.text));
        for (const value of Object.values(row.attrs)) values.add(value);
        rows.push(row);
    }
    return rows;
}

// Only source-backed text and image references can enter a draft. The worker
// controls selection, ordering and headings, but cannot register new sources.
function checked(result) {
    if (!result || typeof result !== "object") return "invalid";
    const raw = [...sources];
    if (typeof result.inspect === "string") {
        const sample = result.inspect;
        if (!sample || sample.length > 4096 ||
            !(raw.some(s => s.includes(sample)) || [...fragments].some(s => s.includes(sample)))) return "invalid";
        return JSON.stringify({inspect: sample});
    }
    const bounded = text => typeof text === "string" && text.length <= 480000 && text.trim();
    let scans = 0;
    const original = s => {
        if (values.has(compact(s))) return true;
        const encoded = JSON.stringify(s).slice(1,-1);
        for (const doc of raw) {
            scans += doc.length;
            if (scans > 128000000) return false;
            if (doc.includes(s) || (s !== encoded && doc.includes(encoded))) return true;
        }
        return false;
    };
    if (!Array.isArray(result.blocks) || result.blocks.length > 4000) return "invalid";
    if (!result.blocks.length) return "empty";
    const title = bounded(result.title);
    if (!title || title.length > 512 || !original(title)) return "unverified";
    const blocks = [];
    let size = 0;
    for (const b of result.blocks) {
        if (!b || typeof b !== "object") return "invalid";
        if (bounded(b.text) && b.image == null) {
            size += b.text.length;
            if (size > 480000 || !original(b.text)) return "unverified";
            blocks.push({text:b.text.trim(), heading:b.heading === true});
        } else if (bounded(b.image) && b.text == null && b.image.length <= 4096) {
            if (!original(b.image)) return "unverified";
            blocks.push({image:new URL(b.image, url).href});
        } else return "invalid";
    }
    return JSON.stringify({title, blocks});
}

// The host supplies an empty URL only for standalone, offline computation.
const offline = !url;
const handle = URL.createObjectURL(new Blob(["(", bootstrap.toString(), ")();\nasync function extract(html,url,query,fetch,browser){\n", script, "\n}"], {type:"text/javascript"}));
let worker, cpuTimer, wallTimer, active = true, pending = false, issue = "";
try {
    worker = new Worker(handle);
    return await new Promise(resolve => {
        const resume = () => { cpuTimer = setTimeout(() => resolve("timeout"), 1500); };
        resume();
        wallTimer = setTimeout(() => resolve("timeout"), 45000);
        globalThis.cancelClip = () => resolve("cancelled");
        worker.onerror = () => resolve("syntax");
        worker.onmessage = async ({data}) => {
            if (!active || pending || !data) return resolve("invalid");
            if ("result" in Object(data)) {
                try {
                    if (offline) {
                        const value = JSON.stringify({result: data.result});
                        resolve(value.length <= 32768 && value !== "{}" ? value : "invalid");
                    } else {
                        resolve(checked(data.result));
                    }
                } catch { resolve("invalid"); }
                return;
            }
            if (data.failure) return resolve(issue || (data.failure === "type" ? "type" : "runtime"));
            if (offline) return resolve("invalid");
            const {op,arg,ms,source} = data;
            if (!["query","fetch","open","waitFor","scroll","html"].includes(op) ||
                typeof arg !== "string" || arg.length > 4096 || !Number.isFinite(ms)) return resolve("invalid");
            pending = true;
            clearTimeout(cpuTimer);
            let reply;
            try {
                if (op === "query") {
                    reply = {value:queryDOM(arg, source)};
                } else {
                    const value = await window.webkit.messageHandlers.clipTool.postMessage({op,arg,ms});
                    if (op === "fetch" || op === "html") sources.add(value);
                    reply = {value};
                }
                issue = "";
            } catch {
                issue = op === "query" ? "query" : "network";
                reply = {error:issue};
            }
            if (!active) return;
            pending = false;
            resume();
            worker.postMessage(reply);
        };
        worker.postMessage({url, html});
    });
} finally {
    active = false;
    delete globalThis.cancelClip;
    clearTimeout(cpuTimer);
    clearTimeout(wallTimer);
    worker?.terminate();
    URL.revokeObjectURL(handle);
}
