// 导出图标：应用图标供 Mac 应用使用，service-icons 供启动文件和网页标签页使用。需要 Node 和 Playwright。
// 改动原稿后运行 node tools/app-icons.mjs，再提交生成的图片。
import {readdirSync, readFileSync, mkdirSync, copyFileSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {createRequire} from 'node:module'
const {chromium} = createRequire(import.meta.url)('playwright')
const root = fileURLToPath(new URL('../', import.meta.url))
const services = root + 'design/system/service-icons/'
const browser = await chromium.launch()
const page = await browser.newPage()
for (const [source, output] of [
  [root + 'design/system/app-icons/', root + 'clients/apple/macOS/Sources/SparkMac/AppIcons/'],
  [services, services]
]) {
  mkdirSync(output, {recursive: true})
  for (const file of readdirSync(source).filter(name => name.endsWith('.svg'))) {
    const size = file.endsWith('-小.svg') ? 64 : 1024
    await page.setViewportSize({width: size, height: size})
    const data = readFileSync(source + file).toString('base64')
    await page.setContent(`<style>body{margin:0;background:transparent}img{display:block;width:${size}px}</style><img src="data:image/svg+xml;base64,${data}">`)
    await page.screenshot({path: output + file.replace('.svg', '.png'), omitBackground: true})
  }
}
await browser.close()
copyFileSync(services + 'Spark Team-小.png', root + 'clients/web/icon-team.png')
copyFileSync(services + 'Spark Cloud-小.png', root + 'clients/web/icon-cloud.png')
