// Run after publishing Janny Tools locally with IncludeFrontend=true (see its README).
// node docs/guides/capture/janny.cjs ../janny-tools
// Set JANNY_CHROMIUM to the browser executable if Playwright cannot find it.
const path = require('node:path');
const fs = require('node:fs');
const { createRequire } = require('node:module');
const root = path.resolve(process.argv[2] || '../janny-tools');
const { chromium } = createRequire(path.join(root, 'frontend/package.json'))('playwright');
const web = path.join(root, 'published/wwwroot');
const out = path.join(__dirname, '../screens');

// Match frontend/e2e/staff.spec.ts. No live accounts, requests or writes.
const fixtures = {
  '/api/session': {
    authenticated: true,
    name: 'Sunny Day',
    email: 'staff@example.org',
    accountKey: 'staff-demo',
    access: ['art', 'admin'],
    roles: ['Admin'],
  },
  '/api/art': {
    environment: 'https://fairbooru.org',
    canManageDevelopers: true,
    allowed: ['view_private', 'create_asset', 'edit_tags', 'publish_asset', 'delete_asset'],
    volunteers: [
      {
        id: 1,
        revision: 1,
        email: 'sketch@example.org',
        displayName: 'Sketch',
        status: 'accepted',
        grants: ['view_private', 'create_asset'],
        canManageInvitation: true,
        events: [],
      },
    ],
  },
  '/api/art/developers': {
    developers: [{ userId: 7, name: 'Sunny Day', email: 'sunny.demo@marefair.org', version: 0 }],
  },
};

async function run() {
  fs.accessSync(path.join(web, 'index.html'));
  fs.mkdirSync(out, { recursive: true });
  const browser = await chromium.launch({ executablePath: process.env.JANNY_CHROMIUM });
  try {
    const page = await browser.newPage({
      viewport: { width: 640, height: 1150 },
      deviceScaleFactor: 2,
      reducedMotion: 'reduce',
      colorScheme: 'light',
      serviceWorkers: 'block',
    });
    page.setDefaultTimeout(7000);
    await page.route('**/*', route => {
      const url = new URL(route.request().url());
      if (url.origin !== 'https://janny.invalid' || route.request().method() !== 'GET') return route.abort();
      const file = url.pathname;
      if (Object.hasOwn(fixtures, file)) return route.fulfill({ json: fixtures[file] });
      const local = path.resolve(web, file === '/art' ? 'index.html' : '.' + file);
      if (!local.startsWith(web + path.sep) || !fs.existsSync(local)) return route.fulfill({ status: 404 });
      return route.fulfill({ path: local });
    });
    async function shot(name, selector) {
      const panel = page.locator(selector);
      await panel.waitFor();
      await page.evaluate(() => document.fonts.ready);
      await page.mouse.move(1, 1);
      const file = path.join(out, 'janny-' + name + '.png');
      const bytes = await panel.screenshot({ path: file, animations: 'disabled', caret: 'hide' });
      console.log(file, bytes.readUInt32BE(16), bytes.readUInt32BE(20));
    }
    await page.goto('https://janny.invalid/art');
    const button = name => page.getByRole('button', { name, exact: true });
    await button('Invite volunteer').click();
    await page.getByLabel('Volunteer email').fill('sketch@example.org');
    await page.getByRole('checkbox', { name: 'View private assets' }).check();
    await page.locator('#invite h2').click();
    await shot('invite', '#invite');
    await button('Close form').click();
    await button('Manage developers').click();
    await page.getByRole('searchbox', { name: 'Search verified staff' }).fill('Sunny');
    await button('Grant access').waitFor();
    await page.locator('#developer-heading').click();
    await shot('developers', 'app-developer-access section');
    await button('Close').click();
    await page.locator('.volunteer .disclosure').click();
    await button('Disable volunteer').waitFor();
    await shot('volunteer', 'article.volunteer');
  } finally {
    await browser.close();
  }
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
