// Run from the repository root. Only locally rendered fixture pages and assets
// are served. No login, mail, file submission, or network access is needed.
const { chromium } = require('playwright');
const { mkdir, readFile, stat, unlink } = require('node:fs/promises');

const pages = '_build/guide-pages';
const assets = '_build/guide-static';
const output = 'docs/guides/screens';
const origin = 'https://guide.invalid';

async function checkCaptions(page) {
  await page.goto(origin + '/captions.html');
  await page.evaluate(() => document.fonts.ready);
  const badges = page.locator('.mf-caption .mf-visibility');
  const labels = (await badges.allTextContents()).map(text => text.trim()).sort();
  if (labels.join(',') !== 'Private,Public') throw Error('Expected both visibility labels');
  for (const dark of [false, true]) {
    if (dark) await page.locator('.mf-theme').click();
    for (const width of [320, 390, 768, 1836]) {
      await page.setViewportSize({ width, height: 800 });
      const fits = await badges.evaluateAll(items =>
        items.every(item => {
          const card = item.closest('article').getBoundingClientRect();
          const badge = item.getBoundingClientRect();
          const range = document.createRange();
          range.selectNodeContents(item.lastChild);
          return (
            range.getClientRects().length === 1 &&
            badge.width > 0 &&
            badge.right <= card.right &&
            badge.left >= card.left
          );
        }),
      );
      if (!fits) throw Error(`Visibility badge wraps or escapes the caption at ${width}px`);
    }
  }
  await unlink(pages + '/captions.html');
}

async function capture() {
  await mkdir(output, { recursive: true });
  await stat(assets + '/css/application.css');
  const browser = await chromium.launch({ executablePath: process.env.GUIDE_CHROMIUM });
  try {
    const page = await browser.newPage({
      colorScheme: 'light',
      deviceScaleFactor: 2,
      serviceWorkers: 'block',
    });
    await page.route('**/*', async route => {
      const url = new URL(route.request().url());
      const path = url.pathname;
      if (url.origin !== origin || route.request().method() !== 'GET') return route.abort();
      if (/^\/[a-z-]+\.html$/.test(path)) return route.fulfill({ path: pages + path });
      if (path.startsWith('/img/')) return route.fulfill({ path: 'docs/guides/capture/moon.svg' });
      if (/^\/[\w/-]+\.(css|js|woff2|ico|svg|webp)$/.test(path)) return route.fulfill({ path: assets + path });
      return route.abort();
    });
    const shots = {
      'sign-in': 'main section:first-child',
      accept: 'main section',
      upload: 'main section form',
      'developer-key': 'main section:first-child',
      download: '.mf-info',
    };
    for (const [name, selector] of Object.entries(shots)) {
      await stat(pages + '/' + name + '.html');
      await page.setViewportSize({ width: 488, height: 940 });
      const sample = name === 'accept' ? '#' + 'X'.repeat(43) : '';
      await page.goto(origin + '/' + name + '.html' + sample);
      if (!(await page.locator('body[data-archive-theme="fair-flyer"] .mf-theme[aria-pressed="false"]').isVisible())) {
        throw Error('Build the archive assets and render fresh Fair Flyer example pages before capturing.');
      }
      if (name === 'accept') {
        await page.fill('#volunteer_name', 'Moonbeam');
        if (await page.locator('#archive-link-error').isVisible()) throw Error('Invitation example is incomplete');
      } else if (name === 'upload') {
        await page.setInputFiles('#image_image', {
          name: 'moon-poster.svg',
          mimeType: 'image/svg+xml',
          buffer: await readFile('docs/guides/capture/moon.svg'),
        });
        await page.fill('#image_tag_input', 'safe, moon, poster');
        await page.fill('#image_description', 'Moon poster for the event website.');
      }
      await page.evaluate(() => {
        document.activeElement?.blur();
        return document.fonts.ready;
      });
      const shot = async (target, label) => {
        const area = page.locator(target);
        await area.screenshot({ path: output + '/' + label + '.png', animations: 'disabled' });
        const { width, height } = await area.boundingBox();
        console.log(label, width, height);
      };
      await shot(selector, name);
      if (name === 'sign-in') await shot('main section:nth-child(2)', 'google');
      if (name === 'developer-key') await shot('.mf-nav', 'developer-nav');
      if (name === 'upload') {
        await page.fill('#archive-query', '[private], moon, poster');
        await page.locator('#archive-query').blur();
        await shot('.mf-header', 'artist-nav');
      }
      if (name === 'download') {
        const counts = await page
          .locator('.mf-tag')
          .evaluateAll(tags =>
            Object.fromEntries(tags.map(tag => [tag.firstElementChild.textContent, tag.lastElementChild.textContent])),
          );
        if (counts['artist:sample'] !== '2' || counts['oc:moonbeam'] !== '1' || counts['[private]'] !== '1') {
          throw Error('Unexpected sample tag counts');
        }
        await shot('.mf-tag-panel', 'tags');
        await page.locator('.mf-tag-editor summary').click();
        const tags = page.locator('#image_tag_input');
        const original = (await tags.inputValue()).split(',').map(tag => tag.trim());
        if (!original.includes('moon') || !original.includes('oc:moonbeam')) throw Error('Missing example tags');
        await tags.fill(original.map(tag => (tag === 'moon' ? 'crescent moon' : tag)).join(', '));
        await tags.blur();
        await shot('.mf-tag-editor[open]', 'actions');
      }
      await unlink(pages + '/' + name + '.html');
    }
    await checkCaptions(page);
  } finally {
    await browser.close();
  }
}
capture().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
