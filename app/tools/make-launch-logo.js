// Renders the launch screen's logo: the two hearts of tools/make-icon.swift in white on a
// transparent 120 pt square (the 1024 px icon canvas, scaled), at @1x, @2x and @3x. The launch
// screen shows it on black, and LaunchReveal.swift draws the same hearts, so the two line up.
// Needs Node with Playwright (npm i playwright).
// Usage: node tools/make-launch-logo.js   (from app/)
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');

function draw(px) {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = px;
  const ctx = canvas.getContext('2d');
  ctx.scale(px / 1024, px / 1024);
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
  ctx.strokeStyle = '#FFFFFF';
  ctx.lineWidth = 28;
  ctx.stroke(heart(190, 250, 430));
  ctx.globalCompositeOperation = 'destination-out'; // the ring around the front heart is see-through
  ctx.lineWidth = 56;
  ctx.stroke(frontHeart);
  ctx.globalCompositeOperation = 'source-over';
  ctx.fillStyle = '#FFFFFF';
  ctx.fill(frontHeart);
  return canvas.toDataURL('image/png');
}

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage();
  const assets = path.join(__dirname, '..', 'Complice', 'Assets.xcassets');
  const logo = path.join(assets, 'LaunchLogo.imageset');
  fs.mkdirSync(logo, { recursive: true });
  const images = [];
  for (const scale of [1, 2, 3]) {
    const url = await page.evaluate(draw, 120 * scale);
    const name = scale === 1 ? 'logo.png' : `logo@${scale}x.png`;
    fs.writeFileSync(path.join(logo, name), Buffer.from(url.split(',')[1], 'base64'));
    images.push({ filename: name, idiom: 'universal', scale: `${scale}x` });
  }
  fs.writeFileSync(path.join(logo, 'Contents.json'), JSON.stringify({ images, info: { author: 'xcode', version: 1 } }) + '\n');
  // The launch screen's background: black in light and dark mode, like the Classic icon.
  const background = path.join(assets, 'LaunchBackground.colorset');
  fs.mkdirSync(background, { recursive: true });
  const black = { 'color-space': 'srgb', components: { red: '0.000', green: '0.000', blue: '0.000', alpha: '1.000' } };
  fs.writeFileSync(path.join(background, 'Contents.json'), JSON.stringify({ colors: [{ color: black, idiom: 'universal' }], info: { author: 'xcode', version: 1 } }) + '\n');
  await browser.close();
  console.log('Rendered the launch logo');
})();
