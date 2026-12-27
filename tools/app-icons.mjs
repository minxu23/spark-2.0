// 导出图标：应用图标供 Mac 和 iPhone 应用使用，service-icons 供启动文件和网页标签页使用。需要 Node 和 Playwright。
// 改动原稿后运行 node tools/app-icons.mjs，再提交生成的图片。
import {readdirSync, readFileSync, mkdirSync, copyFileSync, writeFileSync} from 'node:fs'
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
// iOS 自己裁圆角，所以图标要铺满画布，不带圆角、描边和投影。默认是一笔成星，另外五个是备选图标，
// 名字和 iOS 应用里的 AppIcon.swift 一一对应。备选图标另出一张小图给选图标的页面用。
const assets = root + 'clients/apple/iOS/Spark/Assets.xcassets/'
for (const [id, name] of [['stars', '双星'], ['sea', '星映海面'], ['book', '书中光'], ['stroke', '一笔成星'], ['paper', '纸上一笔'], ['page', '翻页见夜空']]) {
  const phone = readFileSync(root + `design/system/app-icons/${name}.svg`, 'utf8')
    .replace('viewBox="0 0 1024 1024"', 'viewBox="100 100 824 824"')
    .replaceAll(/ (?:clip-path="url\(#\w\dc\)"|filter="url\(#\w\ds\)")/g, '')
    .replaceAll(/<path d="M512 100L[^"]*Z"( [^>]*)?\/>/g, (whole, style) => style?.includes('fill="none"') ? '' : `<rect width="1024" height="1024"${style ?? ''}/>`)
  const picture = `data:image/svg+xml;base64,${Buffer.from(phone).toString('base64')}`
  // 一笔成星成为默认之前是备选图标，当时选了它的手机还记着这个名字，所以两份都要出。
  const app = {idiom: 'universal', platform: 'ios', size: '1024x1024'}
  for (const [size, folder, file, contents] of [
    ...(id === 'stroke' ? [[1024, 'AppIcon.appiconset', 'AppIcon.png', app]] : []),
    [1024, `AppIcon-${id}.appiconset`, 'AppIcon.png', app],
    [192, `Icon-${id}.imageset`, 'Icon.png', {idiom: 'universal'}]
  ]) {
    mkdirSync(assets + folder, {recursive: true})
    await page.setViewportSize({width: size, height: size})
    await page.setContent(`<style>body{margin:0}img{display:block;width:${size}px}</style><img src="${picture}">`)
    await page.screenshot({path: `${assets}${folder}/${file}`})
    writeFileSync(`${assets}${folder}/Contents.json`, JSON.stringify({images: [{filename: file, ...contents}], info: {author: 'xcode', version: 1}}, null, 2) + '\n')
  }
}
await browser.close()
copyFileSync(services + 'Spark Team-小.png', root + 'clients/web/icon-team.png')
copyFileSync(services + 'Spark Cloud-小.png', root + 'clients/web/icon-cloud.png')
