// 导出图标：应用图标供 Mac 和 iPhone 应用使用，service-icons 供启动文件和网页标签页使用。需要 Node 和 Playwright。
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
// iOS 自己裁圆角，所以图标要铺满画布，不带圆角、描边和投影。
const phone = readFileSync(root + 'design/system/app-icons/双星.svg', 'utf8')
  .replace('viewBox="0 0 1024 1024"', 'viewBox="100 100 824 824"')
  .replaceAll(/ (?:clip-path="url\(#t1c\)"|filter="url\(#t1s\)")/g, '')
  .replaceAll(/<path d="M512 100L[^"]*Z"( [^>]*)?\/>/g, (whole, style) => style?.includes('fill="none"') ? '' : `<rect width="1024" height="1024"${style ?? ''}/>`)
await page.setViewportSize({width: 1024, height: 1024})
await page.setContent(`<style>body{margin:0}img{display:block;width:1024px}</style><img src="data:image/svg+xml;base64,${Buffer.from(phone).toString('base64')}">`)
await page.screenshot({path: root + 'clients/apple/iOS/Spark/Assets.xcassets/AppIcon.appiconset/AppIcon.png'})
await browser.close()
copyFileSync(services + 'Spark Team-小.png', root + 'clients/web/icon-team.png')
copyFileSync(services + 'Spark Cloud-小.png', root + 'clients/web/icon-cloud.png')
