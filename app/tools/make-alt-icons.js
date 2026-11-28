// Renders the alternate app icons: the same two overlapping hearts as tools/make-icon.swift, in
// other colors. Needs Node with Playwright (npm i playwright) and Python with Pillow, which drops
// the alpha channel (App Store icons must be opaque).
// Usage: node tools/make-alt-icons.js   (from app/). The Classic preview is a 180 px copy of AppIcon.
const { chromium } = require('playwright');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

// name: [background (a color, or [from, to] for a diagonal gradient), back heart, front heart]
const variants = {
  Paper: ['#FFFFFF', '#000000', '#000000'],
  Play: ['#C2185B', '#FFFFFF', '#FFFFFF'],
  Sunset: [['#FF8A5B', '#D63370'], '#FFFFFF', '#FFFFFF'],
  Midnight: ['#141B3A', '#B9A8FF', '#FFFFFF'],
  Ruby: ['#000000', '#E53950', '#E53950'],
};

function draw([bg, back, front]) {
  const size = 1024;
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = size;
  const ctx = canvas.getContext('2d');
  let fill = bg;
  if (Array.isArray(bg)) {
    fill = ctx.createLinearGradient(0, 0, size, size);
    fill.addColorStop(0, bg[0]);
    fill.addColorStop(1, bg[1]);
  }
  ctx.fillStyle = fill;
  ctx.fillRect(0, 0, size, size);
  // A heart of width w whose bounding box starts at (x, y): the path of make-icon.swift.
  const heart = (x, y, w) => {
    const h = w * 0.9;
    const p = new Path2D();
    p.moveTo(x + w / 2, y + h);
    p.bezierCurveTo(x + w * 0.2, y + h * 0.75, x, y + h * 0.55, x, y + h * 0.3);
    p.arc(x + w * 0.25, y + h * 0.3, w * 0.25, Math.PI, 0, false);
    p.arc(x + w * 0.75, y + h * 0.3, w * 0.25, Math.PI, 0, false);
    p.bezierCurveTo(x + w, y + h * 0.55, x + w * 0.8, y + h * 0.75, x + w / 2, y + h);
    p.closePath();
    return p;
  };
  const frontHeart = heart(400, 380, 430);
  ctx.lineJoin = 'round';
  ctx.strokeStyle = back;
  ctx.lineWidth = 28;
  ctx.stroke(heart(190, 250, 430));
  ctx.strokeStyle = fill; // rings the front heart in the background, so it cuts into the outline
  ctx.lineWidth = 56;
  ctx.stroke(frontHeart);
  ctx.fillStyle = front;
  ctx.fill(frontHeart);
  return canvas.toDataURL('image/png');
}

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage();
  const assets = path.join(__dirname, '..', 'Complice', 'Assets.xcassets');
  for (const [name, colors] of Object.entries(variants)) {
    const url = await page.evaluate(draw, colors);
    const icon = path.join(assets, `AppIcon-${name}.appiconset`);
    const preview = path.join(assets, 'IconPreviews', `IconPreview-${name}.imageset`);
    fs.mkdirSync(icon, { recursive: true });
    fs.mkdirSync(preview, { recursive: true });
    const png = path.join(icon, 'icon.png');
    fs.writeFileSync(png, Buffer.from(url.split(',')[1], 'base64'));
    // Opaque 1024 pt icon, and a 180 px copy the Settings picker can show (app icons can't be loaded by name).
    execFileSync('python3', ['-I', '-c', `
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB')
im.save(sys.argv[1])
im.resize((180, 180), Image.LANCZOS).save(sys.argv[2])
`, png, path.join(preview, 'icon.png')]);
    fs.writeFileSync(path.join(icon, 'Contents.json'),
      JSON.stringify({ images: [{ filename: 'icon.png', idiom: 'universal', platform: 'ios', size: '1024x1024' }], info: { author: 'xcode', version: 1 } }) + '\n');
    fs.writeFileSync(path.join(preview, 'Contents.json'),
      JSON.stringify({ images: [{ filename: 'icon.png', idiom: 'universal' }], info: { author: 'xcode', version: 1 } }) + '\n');
  }
  fs.writeFileSync(path.join(assets, 'IconPreviews', 'Contents.json'), JSON.stringify({ info: { author: 'xcode', version: 1 } }) + '\n');
  await browser.close();
  console.log(`Rendered ${Object.keys(variants).length} alternate icons`);
})();
