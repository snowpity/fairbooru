import { fireEvent, waitFor } from '@testing-library/dom';
import { vi } from 'vitest';
import { startDeveloper } from '../archive-developer';

const snippet = '<div class="mf-snippet"><button hidden>Copy</button><pre><code></code></pre></div>';

function portal() {
  const root = document.createElement('div');
  root.dataset.root = 'https://dev.fairbooru.org/archive';
  root.innerHTML = `
    <input id="developer-key" readonly value="one-time-secret">
    <div id="request-builder" hidden>
      <input type="radio" name="audience" value="public" checked>
      <input type="radio" name="audience" value="preview">
      <input id="batch-tag" value="site-2027">
      <input id="asset-reference" value="moon-poster">
      <input id="asset-version">
      <p hidden id="request-error"></p>
      <div id="requests">${snippet.repeat(3)}</div>
    </div>
    <span class="mf-copy-status"></span>`;
  document.body.replaceChildren(root);
  startDeveloper(root);
  return {
    root,
    commands: () => Array.from(root.querySelectorAll('code'), code => code.textContent),
    preview: () => fireEvent.click(root.querySelector('[value="preview"]')!),
    type: (id: string, value: string) => fireEvent.input(root.querySelector(id)!, { target: { value } }),
  };
}

afterEach(() => {
  vi.unstubAllGlobals();
  document.body.replaceChildren();
});

test('a public build defaults to the current publication with no credentials or live API calls', () => {
  const fetch = vi.fn();
  vi.stubGlobal('fetch', fetch);
  const { commands, type, root } = portal();
  expect(root.querySelector('#request-builder')).toBeVisible();
  expect(commands()[0]).toBe(
    "curl -fsS 'https://dev.fairbooru.org/archive/api/v1/json/search/images?q=site-2027&page=1&per_page=100'",
  );
  expect(commands()[1]).toMatch(/\/api\/v1\/assets\/moon-poster'$/);
  expect(commands()[2]).toContain("/api/v1/assets/moon-poster/download'");
  type('#asset-reference', '210');
  type('#asset-version', '2');
  expect(commands()[1]).toContain("/assets/210?v=2'");
  expect(commands()[2]).toContain("/assets/210/download?v=2'");
  expect(commands().join('')).not.toMatch(/one-time-secret|Bearer|FAIRBOORU_API_KEY/);
  expect(fetch).not.toHaveBeenCalled();
});

test('preview commands encode tag searches and reference the environment secret for every request', () => {
  const { commands, preview, type, root } = portal();
  preview();
  type('#batch-tag', "oc:fair flyer, a'& $(test)");
  type('#asset-version', '4');
  expect(commands()[0]).toContain('/api/developer/images?q=oc%3Afair+flyer%2C+a%27%26+%24%28test%29');
  expect(commands()[2]).toContain('/assets/moon-poster/download?v=4');
  for (const command of commands()) {
    expect(command).toContain('Authorization: Bearer %s');
    expect(command).toContain('"$FAIRBOORU_API_KEY" | curl -fsS -H @-');
    expect(command).not.toContain('one-time-secret');
  }
  fireEvent.click(root.querySelector('[value="public"]')!);
  expect(commands().join('')).not.toMatch(/Bearer|developer|FAIRBOORU_API_KEY/);
});

test.each([
  ['#asset-reference', '../file'],
  ['#asset-reference', "test';echo"],
  ['#asset-reference', 'abc--def'],
  ['#asset-reference', '2147483648'],
  ['#asset-reference', 'a'.repeat(121)],
  ['#asset-version', '0'],
  ['#asset-version', '01'],
  ['#asset-version', '1&v=2'],
  ['#batch-tag', 'fbdev_sample'],
  ['#batch-tag', ' '],
])('clears stale commands when %s is invalid (%s)', (field, invalid) => {
  const { root, commands, type } = portal();
  type(field, invalid);
  expect(root.querySelector('#request-error')).toBeVisible();
  expect(root.querySelector('#requests')).not.toBeVisible();
  expect(commands().join('')).toBe('');
  type(field, '2');
  expect(root.querySelector('#requests')).toBeVisible();
});

test('copy takes only the requested command and selects text if clipboard access fails', async () => {
  const { root, commands, preview } = portal();
  const writeText = vi.fn().mockResolvedValueOnce(undefined).mockRejectedValueOnce(new Error('No clipboard'));
  vi.stubGlobal('navigator', { clipboard: { writeText } });
  preview();
  const [search, metadata] = root.querySelectorAll('button');
  fireEvent.click(search);
  await waitFor(() => expect(root.textContent).toContain('Copied to clipboard'));
  expect(writeText).toHaveBeenCalledWith(commands()[0]);
  fireEvent.click(metadata);
  await waitFor(() => expect(root.textContent).toContain('Copy the selected text manually'));
  expect(window.getSelection()?.toString()).toBe(commands()[1]);
});
