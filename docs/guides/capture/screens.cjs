// Run from the repository root. Only locally rendered fixture pages and assets
// are served. No login, mail, file submission, or network access is needed.
const { chromium } = require('playwright');
const { mkdir, readFile, stat, unlink } = require('node:fs/promises');

const pages = '_build/guide-pages';
const assets = '_build/guide-static';
const output = 'docs/guides/screens';
const origin = 'https://guide.invalid';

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
      actions: 'main section form',
      'developer-key': 'main section:first-child',
      download: 'main section',
    };
    for (const [name, selector] of Object.entries(shots)) {
      await stat(pages + '/' + name + '.html');
      // A short viewport keeps the full image and its download controls legible in one print crop.
      await page.setViewportSize(name === 'download' ? { width: 440, height: 232 } : { width: 488, height: 940 });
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
      } else if (name === 'actions') {
        await page.fill('#change_id', '42');
        await page.selectOption('#change_action', 'edit_tags');
        await page.fill('#change_old_tag_input', 'moon');
        await page.fill('#change_tag_input', 'crescent moon');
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
        await page.fill('#archive-query', 'safe, moon, poster');
        await page.locator('#archive-query').blur();
        await shot('.mf-header', 'artist-nav');
      }
      await unlink(pages + '/' + name + '.html');
    }
  } finally {
    await browser.close();
  }
}
capture().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
