"""Exercise the real disposable JS worker with isolated page and network fixtures."""
import os
from pathlib import Path
import shutil
import subprocess
import unittest

NODE = shutil.which("node")
CHROME = os.environ.get("CHROME_BIN") or shutil.which("google-chrome") or shutil.which("chromium") or shutil.which("chrome")
ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(NODE and CHROME, "Requires Node and Chrome")
class NotebookClipTests(unittest.TestCase):
    def test_generated_programs(self):
        if subprocess.run([NODE, "-e", "require.resolve('playwright')"], cwd=ROOT, capture_output=True).returncode:
            self.skipTest("Requires Playwright")
        result = subprocess.run([NODE, "-"], cwd=ROOT, input=PROGRAM, text=True, encoding="utf-8",
                                capture_output=True, timeout=40, env={**os.environ, "CHROME_BIN": CHROME})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("passed", result.stdout)


PROGRAM = r"""
const { chromium } = require("playwright");
const assert = require("node:assert/strict");
const code = require("node:fs").readFileSync("Hako/Resources/notebook-clip-runner.js", "utf8");
const html = '<title>Title</title><div hidden><aside data-x="1">One</aside><div data-x="2">Two &amp; three</div></div>' +
    '<img data-file="/photo.jpg"><script>throw Error()</script>';
const url = "https://news.example.invalid/story";
(async () => {
    const browser = await chromium.launch({executablePath:process.env.CHROME_BIN, headless:true});
    try {
        const context = await browser.newContext();
        const requests = [];
        await context.route("**/*", route => { requests.push(route.request().url()); return route.abort(); });
        async function run(script, cancel = false, offline = false) {
            const page = await context.newPage();
            const output = await page.evaluate(async ({code,html,url,script,cancel}) => {
                const call = async ({op,arg}) => {
                    if (op === "fetch" && arg === "/data") return JSON.stringify({story:{body:"From JSON"}});
                    if (op === "open" && arg === url || op === "scroll" || op === "waitFor") return true;
                    if (op === "html") return '<custom-item>Rendered</custom-item>';
                    throw Error("tool failure");
                };
                window.webkit = {messageHandlers:{clipTool:{postMessage:call}}};
                const AsyncFunction = Object.getPrototypeOf(async()=>{}).constructor;
                const value = new AsyncFunction("html","url","script",code)(html,url,script);
                if (cancel) setTimeout(()=>globalThis.cancelClip(),50);
                return await value;
            }, {code, html:offline ? "" : html, url:offline ? "" : url, script, cancel});
            await page.close();
            return output;
        }
        const a = JSON.parse(await run("const rows=await query('[data-x]');" +
            "return {title:(await query('title'))[0].text,blocks:rows.reverse().map(n=>({text:n.text})).concat({image:(await query('img'))[0].attrs['data-file']})};"));
        assert.deepEqual(a.blocks.map(b=>b.image || b.text), ["Two & three","One","https://news.example.invalid/photo.jpg"]);
        const b = JSON.parse(await run("await browser.open(); await browser.waitFor('custom-item',300); await browser.scroll();" +
            "const nodes=await query('custom-item',await browser.html()); const data=await (await fetch('/data')).json();" +
            "return {title:'Title',blocks:[{text:nodes[0].text},{text:data.story.body}]};"));
        assert.deepEqual(b.blocks.map(b=>b.text), ["Rendered","From JSON"]);
        const inspect = JSON.parse(await run("return {inspect: (await (await fetch('/data')).text()).slice(0,8)};"));
        assert.equal(inspect.inspect, '{"story"');
        assert.equal(await run("return {title:'Title',blocks:[{text:'invented'}]}"), "unverified");
        assert.equal(await run("return {inspect:'invented'}"), "invalid");
        assert.equal(await run("return await query('*','<p>invented</p>')"), "query");
        assert.equal(await run("return await fetch('https://elsewhere.example.invalid/')"), "network");
        assert.equal(await run("if(self.webkit||self.fetch||self.WebSocket||self.indexedDB) throw Error(); return {blocks:[]}"),"empty");
        assert.equal(await run("return }"), "syntax");
        assert.equal(await run("while(true){}"), "timeout");
        assert.equal(await run("await new Promise(()=>{})",true), "cancelled");
        assert.deepEqual(JSON.parse(await run("return [5,3,8].reduce((a,b)=>a+b)",false,true)),{result:16});
        assert.equal(await run("return await fetch('/data')",false,true),"type");
        assert.equal(await run("self.postMessage({op:'fetch',arg:'/data',ms:0})",false,true),"invalid");
        assert.equal(await run("return 'x'.repeat(33000)",false,true),"invalid");
        assert.equal(await run("return typeof browser + typeof query + typeof self.fetch",false,true),
                     '{"result":"undefinedundefinedundefined"}');
        assert.deepEqual(requests, []);
        console.log("passed");
    } finally { await browser.close(); }
})().catch(e=>{console.error(e); process.exitCode=1;});
"""
