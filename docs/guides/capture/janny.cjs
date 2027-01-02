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
const failedInvite = { id: 2, revision: 1, status: 'failed', grants: ['create_asset'] };
const staffEmail = 'skylark.demo@snowpity.org';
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
    workspaceActive: true,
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
      {
        ...failedInvite,
        email: staffEmail,
        displayName: null,
        canManageInvitation: true,
        events: [],
      },
    ],
  },
  '/api/art/workspace': {
    environment: 'https://fairbooru.org',
    revision: '177c10de-fbc2-4add-a29a-db0d5a4c6e63',
    fresh: true,
    members: [
      {
        userId: 8,
        name: 'Moonbeam',
        email: 'moonbeam.demo@marefair.org',
        grants: [],
        inherited: [],
        canManage: true,
      },
      {
        userId: 9,
        name: 'Skylark',
        email: staffEmail,
        grants: [],
        inherited: [],
        canManage: true,
        invitation: failedInvite,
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
      viewport: { width: 790, height: 1150 },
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
    await button('Choose staff').click();
    await page.getByRole('searchbox', { name: 'Search active staff' }).fill('Moonbeam');
    await page.getByRole('button', { name: /moonbeam\.demo@marefair\.org/ }).click();
    await page.getByRole('checkbox', { name: 'Upload assets' }).check();
    await page.locator('#workspace-heading').click();
    await shot('staff', '#workspace-members');
    await button('Close').click();
    await page.getByRole('heading', { name: 'Volunteers (1)' }).waitFor();
    await page.getByRole('heading', { name: 'Invitations (1)' }).waitFor();
    await shot('roster', 'section.panel:has(article.volunteer)');
    await page.setViewportSize({ width: 640, height: 1150 });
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
    await page.locator('.volunteer .disclosure').filter({ hasText: 'Sketch' }).click();
    await button('Disable volunteer').waitFor();
    await shot('volunteer', 'article.volunteer:has-text("Sketch")');
    await page.locator('.volunteer .disclosure').filter({ hasText: staffEmail }).click();
    await button('Use Google instead').waitFor();
    await shot('staff-invite', `article.volunteer:has-text("${staffEmail}")`);
    await button('Use Google instead').click();
    await button('Grant access').waitFor();
    if (!(await page.getByRole('checkbox', { name: 'Upload assets' }).isChecked())) {
      throw new Error('Missing permissions from the previous staff invitation.');
    }
  } finally {
    await browser.close();
  }
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
