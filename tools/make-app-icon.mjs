// 生成 App 图标（1024×1024、不含 alpha 通道）：
//   设计源文件 Design/favicon.svg（与 Web 端 public/favicon.svg 相同：满幅翡翠底 + 白色房子 + ¥ 负形）
//   产物：FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
//
// 用法（任选其一，产物已提交，平时无需重跑）：
//   npm install --no-save sharp && node tools/make-app-icon.mjs
//   SHARP_MODULE_DIR=<任意已安装 sharp 的 node_modules 目录> node tools/make-app-icon.mjs
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const here = path.dirname(fileURLToPath(import.meta.url))
const require = createRequire(
  process.env.SHARP_MODULE_DIR
    ? path.join(process.env.SHARP_MODULE_DIR, 'noop.js')
    : path.join(here, 'noop.js'),
)
const sharp = require('sharp')

const source = path.join(here, '..', 'Design', 'favicon.svg')
const target = path.join(
  here, '..', 'FamilyBills', 'Resources', 'Assets.xcassets', 'AppIcon.appiconset', 'AppIcon.png',
)

await sharp(source, { density: 384 })
  .resize(1024, 1024)
  .toColourspace('srgb')
  .removeAlpha() // App 图标必须为不透明图
  .png()
  .toFile(target)
console.log('已生成 ' + path.relative(process.cwd(), target))
