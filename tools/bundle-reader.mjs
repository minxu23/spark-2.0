// 从本地安装的 micromark、GFM 扩展及旧版 KaTeX 生成 Mac 和 Web 的离线资源，构建 App 时不需要 Node。
import fs from "node:fs"
import path from "node:path"
import {createRequire} from "node:module"
import {fileURLToPath} from "node:url"
const out = fileURLToPath(new URL("../clients/apple/macOS/Sources/SparkMac/ReaderAssets/", import.meta.url))
const modules = path.resolve(process.argv[2] ?? "node_modules")
const katex = path.resolve(process.argv[3] ?? "katex")
const web = fileURLToPath(new URL("../clients/web/markdown.js", import.meta.url))
const {buildSync} = createRequire(import.meta.url)(path.join(modules, "esbuild"))
const result = buildSync({
 stdin:{contents:`import {micromark} from 'micromark'
 import {gfm,gfmHtml} from 'micromark-extension-gfm'
 window.markdown = source => micromark(source,{extensions:[gfm()],htmlExtensions:[gfmHtml({label:'脚注'})]})`,
 resolveDir:path.dirname(modules)},absWorkingDir:path.dirname(modules),nodePaths:[modules],
 bundle:true,platform:"browser",minify:true,metafile:true,outfile:path.join(out,"markdown.js")
})
const packages = new Set(Object.keys(result.metafile.inputs).map(p=>p.match(/node_modules\/((?:@[^/]+\/)?[^/]+)/)?.[1]).filter(Boolean))
let licenses = ""
for (const name of [...packages].sort()) {
 const dir = path.join(modules,name), file = fs.readdirSync(dir).find(x=>/^licen[cs]e(\.\w+)?$/i.test(x))
 if(!file) throw Error(name)
 licenses += name+" "+JSON.parse(fs.readFileSync(path.join(dir,"package.json"))).version+"\n"+fs.readFileSync(path.join(dir,file),"utf8")+"\n"
}
fs.writeFileSync(path.join(out,"LICENSES.txt"), licenses+"\nKaTeX\n"+fs.readFileSync(path.join(katex,"LICENSE"),"utf8"))
// Web 用同一份解析代码，许可文本放在文件开头。
fs.writeFileSync(web, "/*!\n"+licenses+"*/\n"+fs.readFileSync(path.join(out,"markdown.js"),"utf8"))
fs.copyFileSync(path.join(katex,"katex.min.js"),path.join(out,"math.js"))
const styles=fs.readFileSync(path.join(katex,"katex.min.css"),"utf8")
fs.writeFileSync(path.join(out,"math.css"),styles.replace(/url\((?:["']?)fonts\/([^"')]+\.woff2)["']?\)/g,(_,font)=>"url(data:font/woff2;base64,"+fs.readFileSync(path.join(katex,"fonts",font)).toString("base64")+")"))
console.log(packages.size,"个依赖")
