// Run from the repository root. Only locally rendered fixture pages and assets
// are served. No login, mail, file submission, or network access is needed.
const { chromium } = require('playwright');
const { mkdir, readFile, stat, unlink } = require('node:fs/promises');

const pages = '_build/guide-pages';
const assets = process.env.GUIDE_ASSETS || '_build/guide-static';
const output = process.env.GUIDE_OUTPUT || 'docs/guides/screens';
const origin = 'https://guide.invalid';

async function checkWidths(page, selector, widths = [320, 390, 768, 1836]) {
  const viewport = page.viewportSize();
  for (const width of widths) {
    await page.setViewportSize({ width, height: 800 });
    const fits = await page.locator(selector).evaluateAll(items =>
      items.every(item => {
        const bounds = item.getBoundingClientRect();
        return (
          bounds.width > 0 && bounds.left >= 0 && bounds.right <= innerWidth && item.scrollWidth <= item.clientWidth + 1
        );
      }),
    );
    if (!fits) throw Error(`${selector} does not fit at ${width}px`);
  }
  await page.setViewportSize(viewport);
}

async function checkPortal(page) {
  await page.getByRole('button', { name: 'Generate API key' }).waitFor();
  await page.locator('#request-builder').waitFor();
  const commands = page.locator('#requests code');
  const publicRequests = await commands.allTextContents();
  if (publicRequests.length !== 3 || !publicRequests.every(command => command.includes('/api/v1/'))) {
    throw Error('Expected public commands before choosing a private preview');
  }
  await page.locator('#asset-version').fill('1');
  if (!(await commands.nth(1).textContent()).includes('/api/v1/assets/moon-poster?v=1')) {
    throw Error('The portal should match the public version in the guide');
  }
  await page.locator('#asset-version').fill('');
  await page.locator('input[value="preview"]').check();
  const preview = await commands.allTextContents();
  if (
    !preview[0].includes('/api/developer/images?q=site-2027') ||
    !preview[1].includes('/api/developer/assets/moon-poster') ||
    !preview.every(command => command.includes('FAIRBOORU_API_KEY'))
  ) {
    throw Error('Preview commands must match the guide and reference the build secret');
  }
  await checkWidths(
    page,
    '.mf-portal, .mf-portal section, #request-builder, .mf-snippet:visible',
    [320, 390, 768, 1024, 1440],
  );
}

async function checkSubmission(page, name) {
  const choices = page.locator('.mf-choices');
  const team = choices.locator('input[value="private"]');
  const publish = choices.locator('input[value="public"]');
  const consent = choices.getByRole('checkbox', { includeHidden: true });
  const button = page.locator('.mf-import-buttons button');
  if (!(await team.isChecked()) || (await consent.isChecked()) || (await button.innerText()) !== 'Submit privately') {
    throw Error(name + ' must default to a private submission');
  }
  await publish.check();
  if (!(await consent.isVisible()) || !(await consent.evaluate(input => input.required))) {
    throw Error(name + ' needs an explicit confirmation to publish');
  }
  await consent.check();
  await consent.blur();
  await page.mouse.move(0, 0);
  if ((await button.innerText()) !== 'Publish artwork') throw Error('Missing public submit label');
  if (name === 'upload') {
    const form = await page.locator('.mf-upload').boundingBox();
    const top = (await choices.boundingBox()).y - 4;
    await page.screenshot({
      path: output + '/publish.png',
      clip: { x: form.x, y: top, width: form.width, height: form.y + form.height - top },
      animations: 'disabled',
    });
    // Print the source tabs and file fields at reading size. Web Help also offers the full form.
    const tags = await page.locator('#image_tag_input').boundingBox();
    await page.screenshot({
      path: output + '/upload-choice.png',
      clip: { x: form.x, y: form.y, width: form.width, height: tags.y + tags.height + 6 - form.y },
      animations: 'disabled',
    });
  }
  await checkWidths(page, '.mf-choices, .mf-consent, .mf-import-buttons');
  await team.check();
  if ((await consent.isChecked()) || (await button.innerText()) !== 'Submit privately') {
    throw Error(name + ' retained public confirmation after switching back to private');
  }
}

async function checkCaptions(page) {
  await page.setViewportSize({ width: 432, height: 940 });
  await page.goto(origin + '/captions.html');
  await page.evaluate(() => document.fonts.ready);
  const badges = page.locator('.mf-caption .mf-visibility');
  const labels = await badges.evaluateAll(items =>
    items.map(item => item.closest('article').dataset.imageId + ':' + item.textContent.trim()).sort(),
  );
  if (labels.join(',') !== '42:Private,43:Public') throw Error('Expected private image #42 and public image #43');
  const original = page.getByRole('link', { name: 'Original source' });
  if ((await original.getAttribute('href')) !== 'https://artist.example.test/moon') {
    throw Error('The sample import must link to the artist’s original source');
  }
  // Keep the search, navigation and both thumbnail icons together in the guide.
  const captions = page.locator('.mf-caption');
  const bottom = await captions.evaluateAll(items =>
    Math.max(...items.map(item => item.getBoundingClientRect().bottom)),
  );
  await page.screenshot({
    path: output + '/artist-nav.png',
    clip: { x: 0, y: 0, width: page.viewportSize().width, height: Math.ceil(bottom) },
    animations: 'disabled',
  });
  for (const width of [320, 390, 768, 1836]) {
    await page.setViewportSize({ width, height: 800 });
    const fits = await badges.evaluateAll(items =>
      items.every(item => {
        const caption = item.closest('.mf-caption');
        const row = caption.getBoundingClientRect();
        const credit = caption.querySelector('.mf-credit').getBoundingClientRect();
        const selector = item.textContent.trim() === 'Private' ? '.fa-lock' : '.fa-globe';
        const icon = item.querySelector(selector)?.getBoundingClientRect();
        const source = caption.parentElement.querySelector('.mf-original')?.getBoundingClientRect();
        return (
          icon?.width > 0 &&
          icon.height > 0 &&
          icon.right <= row.right &&
          icon.left >= credit.right &&
          icon.top >= row.top &&
          icon.bottom <= row.bottom &&
          (!source || (source.left >= row.right && source.right <= innerWidth))
        );
      }),
    );
    if (!fits) throw Error(`Visibility icon overlaps the credit or escapes the caption at ${width}px`);
  }
  await unlink(pages + '/captions.html');
}

async function checkBrowsing(page) {
  await page.setViewportSize({ width: 432, height: 800 });
  await page.goto(origin + '/directory.html');
  await page.evaluate(() => document.fonts.ready);
  const groups = await page.locator('.mf-tag-group h3').allTextContents();
  if (!groups[0]?.startsWith('Original characters') || !groups[1]?.startsWith('Artists')) {
    throw Error('The tag directory must start with OCs and artists');
  }
  await checkWidths(page, '.mf-tag-list, .mf-tag');
  await page.locator('.mf-directory').screenshot({ path: output + '/tag-directory.png' });

  await page.goto(origin + '/browse.html');
  await page.evaluate(() => document.fonts.ready);
  const pager = page.locator('.mf-pages');
  if ((await page.locator('article.mf-print').count()) !== 100 || !(await pager.innerText()).includes('Page 1 of 2')) {
    throw Error('Expected the first 100 of 102 matching pictures');
  }
  await checkWidths(page, '.mf-pages, .mf-page-numbers, .mf-page-sizes');
  await pager.screenshot({ path: output + '/artwork-pages.png' });

  await page.goto(origin + '/jump.html');
  await page.evaluate(() => document.fonts.ready);
  await checkWidths(page, '.mf-pages, .mf-page-numbers, .mf-page-sizes, .mf-jump');
  const jump = pager.getByRole('spinbutton', { name: 'Page' });
  const field = await jump.boundingBox();
  const go = await pager.getByRole('button', { name: 'Go' }).boundingBox();
  if (Math.abs(field.y - go.y) > 1) throw Error('The page input and Go button must stay on one line');
  await jump.fill('9');
  const params = await pager.locator('form').evaluate(form => Object.fromEntries(new FormData(form)));
  if (params.page !== '9' || params.per_page !== '10' || params.q !== 'moon' || params.scope !== 'all') {
    throw Error('Jumping to a page must preserve the search, visibility and page size');
  }
  for (const name of ['browse', 'jump', 'directory']) await unlink(pages + '/' + name + '.html');
}

async function checkBulk(page) {
  await page.setViewportSize({ width: 480, height: 1080 });
  await page.goto(origin + '/bulk.html');
  await page.getByRole('button', { name: 'Choose folder' }).waitFor();
  await page.setInputFiles('#bulk-files', [
    { name: 'moon-poster.svg', mimeType: 'image/svg+xml', buffer: await readFile('docs/guides/capture/moon.svg') },
    { name: 'moon-sticker.png', mimeType: 'image/png', buffer: await readFile('docs/guides/capture/moon.png') },
  ]);
  await page.locator('#bulk-items li').nth(1).waitFor();
  await page.fill('#bulk-tag', 'site-2027');
  await page.selectOption('#bulk-rating', 'safe');
  const ratings = await page.locator('#bulk-items select option:checked').allTextContents();
  if (ratings.join(',') !== 'Use batch,Use batch') throw Error('Expected the batch rating for both files');
  await page.locator('#bulk-permission').check();
  await page.evaluate(() => document.fonts.ready);
  await page.mouse.move(0, 0);
  await page.locator('#bulk-drop').screenshot({ path: output + '/bulk-picker.png' });
  const fields = await page.locator('.mf-bulk-fields').boundingBox();
  const send = await page.locator('#bulk-send').boundingBox();
  await page.screenshot({
    path: output + '/bulk-fields.png',
    clip: { x: fields.x, y: fields.y, width: fields.width, height: send.y + send.height - fields.y + 4 },
  });
  await checkWidths(page, '.mf-bulk, #bulk-drop, #bulk-items li, .mf-bulk-fields');
  await page.goto(origin + '/review.html');
  await page.evaluate(() => document.fonts.ready);
  await page.getByRole('button', { name: 'Mark ready' }).waitFor();
  if (await page.getByText('Make public', { exact: true }).count()) throw Error('Cannot publish before review');
  const history = page.locator('section.mf-panel:has(.mf-versions)');
  await history.getByRole('link', { name: 'Add version' }).waitFor();
  if ((await history.locator('li').count()) !== 2) throw Error('Expected two versions of the example poster');
  await history.screenshot({ path: output + '/bulk-history.png' });
  await page.locator('#tag-review').screenshot({ path: output + '/bulk-review.png' });
  await checkWidths(page, '#tag-review, .mf-versions, .mf-asset-row');
  for (const name of ['bulk', 'review']) await unlink(pages + '/' + name + '.html');
}

async function capture() {
  await mkdir(output, { recursive: true });
  await stat(assets + '/css/application.css');
  const browser = await chromium.launch({ executablePath: process.env.GUIDE_CHROMIUM });
  try {
    const page = await browser.newPage({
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
      'developer-sign-in': 'main section.mf-access',
      accept: 'main section',
      upload: '.mf-upload',
      import: '.mf-import-review',
      'developer-key': '#developer-key-panel',
      download: '.mf-info',
    };
    for (const [name, selector] of Object.entries(shots)) {
      await stat(pages + '/' + name + '.html');
      await page.setViewportSize({ width: name === 'import' ? 828 : 432, height: 940 });
      const sample = name === 'accept' ? '#' + 'X'.repeat(43) : '';
      await page.goto(origin + '/' + name + '.html' + sample);
      if (name === 'accept') {
        await page.fill('#volunteer_name', 'Moonbeam');
        if (await page.locator('#archive-link-error').isVisible()) throw Error('Invitation example is incomplete');
      } else if (name === 'upload') {
        await page.getByRole('link', { name: 'Import from Booru' }).waitFor();
        await page.setInputFiles('#image_image', {
          name: 'moon-poster.svg',
          mimeType: 'image/svg+xml',
          buffer: await readFile('docs/guides/capture/moon.svg'),
        });
        await page.fill('#image_tag_input', 'safe, moon, poster');
        await page.fill('#image_description', 'Moon poster for the event website.');
      } else if (name === 'import') {
        const review = page.locator(selector);
        for (const required of [
          'artist.example.test/moon',
          'I have permission to reuse this artwork',
          'Submit privately',
        ]) {
          if (!(await review.innerText()).includes(required)) throw Error('Missing import example text: ' + required);
        }
        await review.locator('img').evaluate(img => img.decode());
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
      if (name === 'upload' || name === 'import') await checkSubmission(page, name);
      if (name === 'sign-in') await shot('main section:nth-child(2)', 'google');
      if (name === 'developer-sign-in') {
        const panel = page.locator(selector);
        if (!(await panel.getByRole('heading', { name: 'Sign in to manage your API key' }).isVisible())) {
          throw Error('Expected the signed-out developer instructions');
        }
        const login = panel.getByRole('link', { name: 'Sign in', exact: true });
        if ((await login.getAttribute('href')) !== '/sessions/new?next=developer') {
          throw Error('Sign-in link must return to the developer page');
        }
        await checkWidths(page, selector);
      }
      if (name === 'developer-key') {
        await shot('.mf-nav', 'developer-nav');
        await checkPortal(page);
        await page.locator('.mf-account summary').click();
        const account = page.locator('.mf-account a[href="/account"]');
        if (!(await account.isVisible())) throw Error('Expected the Account menu to open a browser page');
        await checkWidths(page, '.mf-account .mf-menu');
      }
      if (name === 'download') {
        const header = await page.locator(selector).innerText();
        if (!header.includes('Private') || !header.includes('Make public')) {
          throw Error('Expected a private image with a publishing action');
        }
        const toggle = page.locator('.mf-publish summary');
        await toggle.click();
        await page.mouse.move(0, 0);
        await page.getByRole('button', { name: 'Confirm publication' }).waitFor();
        await shot('.mf-publish form', 'confirm');
        await checkWidths(page, '.mf-info, .mf-publish form');
        await toggle.click();
        await shot('.mf-import-credit', 'credit');
        const counts = await page
          .locator('.mf-tag')
          .evaluateAll(tags =>
            Object.fromEntries(tags.map(tag => [tag.firstElementChild.textContent, tag.lastElementChild.textContent])),
          );
        if (counts['artist:sample'] !== '2' || counts['oc:moonbeam'] !== '1' || counts.private !== '1') {
          throw Error('Unexpected sample tag counts');
        }
        await shot('.mf-tag-panel', 'tags');
        await page.locator('.mf-tag-editor summary').click();
        await page.mouse.move(0, 0);
        const tags = page.locator('#image_tag_input');
        const original = (await tags.inputValue()).split(',').map(tag => tag.trim());
        if (!original.includes('moon') || !original.includes('oc:moonbeam')) throw Error('Missing example tags');
        await tags.fill(original.map(tag => (tag === 'moon' ? 'crescent moon' : tag)).join(', '));
        await tags.blur();
        await shot('.mf-tag-editor[open]', 'actions');
      }
      await unlink(pages + '/' + name + '.html');
    }
    await checkBulk(page);
    await checkCaptions(page);
    await checkBrowsing(page);
  } finally {
    await browser.close();
  }
}
capture().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
