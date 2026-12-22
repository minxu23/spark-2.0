// 将 design/system/app-icons 的矢量原稿导出为应用使用的 PNG。需要 Node 和 Playwright。
// 改动原稿后运行 node tools/app-icons.mjs，再提交生成的图片。
import {readdirSync, readFileSync, mkdirSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {createRequire} from 'node:module'
const {chromium} = createRequire(import.meta.url)('playwright')
const root = fileURLToPath(new URL('../', import.meta.url))
const source = root + 'design/system/app-icons/'
const output = root + 'clients/apple/macOS/Sources/SparkMac/AppIcons/'
mkdirSync(output, {recursive: true})
const browser = await chromium.launch()
const page = await browser.newPage()
for (const file of readdirSync(source).filter(name => name.endsWith('.svg'))) {
  // 双星同时用于安装包图标，需要 1024。其余只在程序坞和设置中显示。
  const size = file.endsWith('-小.svg') ? 64 : file === '双星.svg' ? 1024 : 512
  await page.setViewportSize({width: size, height: size})
  const data = readFileSync(source + file).toString('base64')
  await page.setContent(`<style>body{margin:0;background:transparent}img{display:block;width:${size}px}</style><img src="data:image/svg+xml;base64,${data}">`)
  await page.screenshot({path: output + file.replace('.svg', '.png'), omitBackground: true})
}
await browser.close()
