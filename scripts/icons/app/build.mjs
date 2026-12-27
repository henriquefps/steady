// Rebuilds the app icon from glyph.svg: node scripts/icons/app/build.mjs, from the repository's root.
// Needs sharp somewhere (npm i sharp in a scratch folder, then NODE_PATH=<it>/node_modules).
import { createRequire } from 'node:module'
import { readFileSync, writeFileSync } from 'node:fs'
const sharp = createRequire(process.env.NODE_PATH + '/')('sharp')

const here = 'scripts/icons/app/', set = 'App/Assets.xcassets/AppIcon.appiconset/'
const glyph = name => readFileSync(here + name, 'utf8').replace(/<svg[^>]*>|<\/svg>/g, '')
// macOS's grid: an 824 tile in a 1024 canvas.
const tile = name => `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<rect x="100" y="100" width="824" height="824" rx="185" fill="#0a0a0a"/><g transform="translate(100 100) scale(6.4375)">${glyph(name)}</g></svg>\n`
const draw = (name, pixels, file) => sharp(Buffer.from(tile(name)), { density: 72 }).resize(pixels).png().toFile(file)

const images = []
for (const size of [16, 32, 128, 256, 512]) for (const scale of [1, 2]) {
  const pixels = size * scale, filename = `icon-${size}@${scale}x.png`
  await draw(pixels <= 32 ? 'glyph-small.svg' : 'glyph.svg', pixels, set + filename)
  images.push({ filename, idiom: 'mac', scale: `${scale}x`, size: `${size}x${size}` })
}
writeFileSync(set + 'Contents.json', JSON.stringify({ images, info: { author: 'xcode', version: 1 } }, null, 2) + '\n')
writeFileSync('docs/img/icon.svg', tile('glyph.svg'))
