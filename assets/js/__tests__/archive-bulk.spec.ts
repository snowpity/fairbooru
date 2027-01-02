import { createHash, webcrypto } from 'node:crypto';
import { fireEvent, waitFor } from '@testing-library/dom';
import { vi } from 'vitest';
import { startBulk } from '../archive-bulk';
import { assetName, droppedFiles, identify } from '../archive-files';
import { request, type Item } from '../archive-batches';

function art(name: string, contents = name) {
  const file = new File([contents], name);
  // jsdom File doesn't expose arrayBuffer on all supported versions.
  return Object.assign(file, { arrayBuffer: async () => new TextEncoder().encode(contents).buffer });
}

function digest(text: string) {
  return createHash('sha512').update(text).digest('hex');
}

function item(id: number, filename: string, changes: Partial<Item> = {}): Item {
  return {
    id,
    name: assetName(filename, digest(filename)),
    digest: digest(filename),
    rating: 'safe',
    status: 'pending',
    image_id: null,
    conflict_id: null,
    replaceable: false,
    can_tag: false,
    public: false,
    error: null,
    choice: null,
    target_id: null,
    ...changes,
  };
}

function batch(...items: Item[]) {
  return { id: 74, tag: 'website art', rating: 'safe', items };
}

const get = <T extends HTMLElement = HTMLElement>(selector: string) => document.querySelector<T>(selector)!;
const api = '/fair/images/bulk/batches';
const fetchMock = vi.fn<typeof fetch>();

function open(options: { saved?: boolean; target?: number } = {}) {
  history.replaceState(null, '', options.saved ? '/fair/images/bulk?batch=74' : '/fair/images/bulk');
  document.body.innerHTML = `
    <meta name="csrf-token" content="fixture">
    <section class="mf-bulk" data-path="/fair/images/bulk">
      <p id="bulk-alert" hidden></p>
      <form id="bulk-form">
        <fieldset disabled>
          <div id="bulk-drop">
            <input type="file" id="bulk-files" multiple>
            <button type="button" id="bulk-pick">Choose files</button>
            <input type="file" id="bulk-folder" multiple>
            <button type="button" id="bulk-pick-folder">Choose folder</button>
          </div>
          <input id="bulk-tag" required>
          <select id="bulk-rating" required>
            <option>Choose a rating</option><option>safe</option><option>suggestive</option>
          </select>
          <p id="bulk-summary"></p><p id="bulk-hint"></p><ul id="bulk-items"></ul>
          <label><input type="checkbox" id="bulk-permission" required>Permission</label>
          <button id="bulk-send" type="submit">Import privately</button>
          <button id="bulk-tag-matches" type="button" hidden></button>
        </fieldset>
        <button id="bulk-refresh" type="button" hidden>Refresh</button>
      </form>
    </section>`;
  const root = get('.mf-bulk');
  if (options.target) {
    root.dataset.target = String(options.target);
    root.dataset.name = `image-${options.target}`;
  }
  startBulk(root);
}

function idle() {
  return waitFor(() => expect(get('fieldset')).toBeEnabled());
}

async function choose(...files: File[]) {
  fireEvent.change(get('#bulk-files'), { target: { files } });
  await idle();
}

function submit() {
  fireEvent.input(get('#bulk-tag'), { target: { value: 'website art' } });
  fireEvent.change(get('#bulk-rating'), { target: { value: 'safe' } });
  get('#bulk-permission').click();
  get('#bulk-send').click();
  return idle();
}

beforeEach(() => {
  vi.stubGlobal('crypto', webcrypto);
  vi.stubGlobal('fetch', fetchMock);
});

afterEach(() => {
  document.body.replaceChildren();
  history.replaceState(null, '', '/');
  vi.useRealTimers();
  vi.unstubAllGlobals();
  fetchMock.mockReset();
});

describe('bulk file selection', () => {
  it('keeps generated names stable, bounded and distinct from reserved IDs', () => {
    expect(assetName('Soirée_#2.AVIF', '')).toBe('soiree-2');
    expect(assetName('123.jpg', '')).toBe('art-123');
    expect(assetName('2027-01-02.png', '')).toBe('art-2027-01-02');
    expect(assetName(`${'9'.repeat(115)}-2027.png`, '')).toBe(`art-${'9'.repeat(115)}`);
    expect(assetName('image-42.png', '')).toBe('art-image-42');
    expect(assetName('🌈.webp', digest('rainbow'))).toBe(`art-${digest('rainbow').slice(0, 12)}`);
    expect(assetName(`${'a'.repeat(119)}-word.png`, '')).toBe('a'.repeat(119));
  });

  it('walks nested folders and all directory pages', async () => {
    const leaf = (name: string) => ({ isFile: true, file: (resolve: (file: File) => void) => resolve(art(name)) });
    const folder = (...pages: unknown[][]) => ({
      isDirectory: true,
      createReader: () => ({ readEntries: (resolve: (entries: unknown[]) => void) => resolve(pages.shift() || []) }),
    });
    const directory = folder([leaf('first.png')], [folder([leaf('second.avif')])]);
    const data = { items: [{ kind: 'file', webkitGetAsEntry: () => directory }] } as unknown as DataTransfer;
    expect((await droppedFiles(data)).map(file => file.name)).toEqual(['first.png', 'second.avif']);
  });

  it('hashes by content and reports repeated or unsupported files', async () => {
    const files = [art('one.webp', 'same'), art('two.jpeg', 'same'), art('hidden.txt'), art('empty.png', '')];
    const { unique, skipped, repeats } = await identify(files, false, vi.fn());
    expect(Array.from(unique.keys())).toEqual([digest('same')]);
    expect(skipped).toEqual(['hidden.txt', 'empty.png']);
    expect(repeats).toBe(1);
    await expect(identify(files, true, vi.fn())).rejects.toThrow('one file');
    await expect(identify(Array(1001).fill(files[0]), false, vi.fn())).rejects.toThrow('1,000');
  });

  it('prompts for two different local files with the same name and clears previous consent', async () => {
    open();
    await choose(art('title.png'));
    expect(get('#bulk-rating')).toBeInvalid();
    expect(get<HTMLSelectElement>('#bulk-items select').selectedOptions[0].text).toBe('Use batch');
    get('#bulk-permission').click();
    await choose(art('title.webp'));
    expect(get('#bulk-permission')).not.toBeChecked();
    const second = get<HTMLInputElement>('#bulk-items li:nth-child(2) input');
    expect(second).toBeInvalid();
    fireEvent.input(second, { target: { value: 'alt-title' } });
    expect(second).toBeValid();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('matches the server size limit in both the file check and the warning', async () => {
    open();
    const maximum = Object.defineProperty(art('cover.png'), 'size', { value: 125 * 1024 * 1024 });
    const oversized = Object.defineProperty(art('large.png'), 'size', { value: maximum.size + 1 });
    await choose(maximum, oversized);
    expect(get('#bulk-items')).toHaveTextContent('cover.png');
    expect(get('#bulk-items')).not.toHaveTextContent('large.png');
    expect(get('#bulk-alert')).toHaveTextContent('large.png');
    expect(get('#bulk-alert')).toHaveTextContent('125 MiB');
    expect(fetchMock).not.toHaveBeenCalled();
  });
});

describe('Fairbooru private batch uploads', () => {
  it('posts only reviewed names and ratings, then uploads a file per request with a neutral filename', async () => {
    open();
    const one = item(2, 'personal-notes.png', { name: 'cover', rating: 'suggestive' });
    const two = item(3, 'icon.avif');
    fetchMock
      .mockResolvedValueOnce(Response.json(batch(one, two)))
      .mockResolvedValueOnce(Response.json({ ...one, status: 'ready', image_id: 25 }))
      .mockResolvedValueOnce(Response.json({ ...two, status: 'ready', image_id: 26 }));
    await choose(art('personal-notes.png'), art('icon.avif'));
    fireEvent.input(get('#bulk-items input'), { target: { value: 'cover' } });
    fireEvent.change(get('#bulk-items select'), { target: { value: 'suggestive' } });
    await submit();
    const [[url, create], [first, upload]] = fetchMock.mock.calls;
    expect(url).toBe(api);
    expect(JSON.parse(String(create!.body))).toEqual({
      tag: 'website art',
      rating: 'safe',
      permission: true,
      items: [
        { digest: one.digest, name: 'cover', rating: 'suggestive' },
        { digest: two.digest, name: 'icon', rating: 'safe' },
      ],
    });
    expect(first).toBe(`${api}/74/2`);
    expect((upload!.headers as Headers).get('x-csrf-token')).toBe('fixture');
    const fields = upload!.body as FormData;
    expect((fields.get('file') as File).name).toBe('upload.png');
    expect(fields.get('choice')).toBe('new');
    expect(fetchMock).toHaveBeenCalledTimes(3);
    expect(location.search).toBe('?batch=74');
    expect(get('#bulk-items a')).toHaveAttribute('href', '/fair/images/25');
    expect(get('#bulk-summary')).toHaveTextContent('2 of 2 complete');
  });

  it('does not replay completed files or accept changed content while resuming', async () => {
    const done = item(1, 'done.jpg', { status: 'ready', image_id: 42 });
    const pending = item(2, 'later.png');
    const saved = batch(done, pending);
    fetchMock
      .mockResolvedValueOnce(Response.json(saved))
      .mockResolvedValueOnce(Response.json(saved))
      .mockResolvedValueOnce(Response.json({ ...pending, status: 'ready' }));
    open({ saved: true });
    await idle();
    await choose(art('done.jpg'), art('later.png', 'modified'));
    expect(get('#bulk-alert')).toHaveTextContent('1 new or changed file skipped');
    expect(get('#bulk-alert')).toHaveTextContent('later.png');
    expect(get('#bulk-hint')).toHaveTextContent('1 missing file');
    expect(get('#bulk-send')).toBeDisabled();
    await choose(art('renamed.png', 'later.png'));
    expect(get('#bulk-alert')).not.toBeVisible();
    expect(get('#bulk-hint')).not.toHaveTextContent('missing file');
    get('#bulk-send').click();
    await idle();
    expect(fetchMock.mock.calls.map(([url]) => url)).toEqual([`${api}/74`, `${api}/74`, `${api}/74/2`]);
  });

  it('retains each rejected upload message on refresh until retry or changed status', async () => {
    const cover = item(1, 'cover.png');
    const icon = item(2, 'icon.png');
    const next = batch(cover, { ...icon, status: 'ready', image_id: 72 });
    fetchMock
      .mockResolvedValueOnce(Response.json(batch(cover, icon)))
      .mockResolvedValueOnce(Response.json({ error: 'Check the cover format.' }, { status: 422 }))
      .mockResolvedValueOnce(Response.json({ error: 'The icon changed.' }, { status: 409 }))
      .mockResolvedValueOnce(Response.json(batch(cover, icon)))
      .mockResolvedValueOnce(Response.json(next))
      .mockResolvedValueOnce(Response.json(next))
      .mockResolvedValueOnce(Response.json({ ...cover, status: 'ready', image_id: 73 }));
    open();
    await choose(art('cover.png'), art('icon.png'));
    await submit();
    get('#bulk-refresh').click();
    await idle();
    expect(get('#bulk-items')).toHaveTextContent('Check the cover format.');
    expect(get('#bulk-items')).toHaveTextContent('The icon changed.');
    expect(get('#bulk-summary')).toHaveTextContent('2 failed');
    get('#bulk-refresh').click();
    await idle();
    expect(get('#bulk-items')).toHaveTextContent('Check the cover format.');
    expect(get('#bulk-items')).not.toHaveTextContent('The icon changed.');
    expect(get('#bulk-summary')).toHaveTextContent('1 failed');
    get('#bulk-send').click();
    await idle();
    expect(get('#bulk-items')).not.toHaveTextContent('Check the cover format.');
    expect(get('#bulk-summary')).toHaveTextContent('2 of 2 complete');
    expect(fetchMock.mock.lastCall?.[0]).toBe(`${api}/74/1`);
  });

  it('offers replacements only to authorized uploaders and saves the choice before the file', async () => {
    const one = item(1, 'cover.png', { status: 'conflict', conflict_id: 82, replaceable: true });
    const two = item(2, 'poster.png', { status: 'conflict', conflict_id: 95 });
    const saved = batch(one, two);
    fetchMock
      .mockResolvedValueOnce(Response.json(saved))
      .mockResolvedValueOnce(Response.json(saved))
      .mockResolvedValueOnce(Response.json(batch({ ...one, choice: 'replace', target_id: 82 }, two)))
      .mockResolvedValueOnce(Response.json({ ...one, status: 'ready', image_id: 101, conflict_id: null }));
    open();
    await choose(art('cover.png'), art('poster.png'));
    await submit();
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(get('#bulk-items li:last-child select')).not.toHaveTextContent('Add version');
    fireEvent.change(get('#bulk-items select'), { target: { value: 'replace' } });
    get('#bulk-send').click();
    await idle();
    const [, , [choicesUrl, choices], [url, post]] = fetchMock.mock.calls;
    expect(choicesUrl).toBe(`${api}/74/choices`);
    expect(JSON.parse(String(choices!.body))).toEqual({
      items: [{ id: 1, choice: 'replace', name: 'cover', target_id: 82 }],
    });
    expect(url).toBe(`${api}/74/1`);
    const body = post!.body as FormData;
    expect(body.get('target_id')).toBe('82');
    expect(body.get('choice')).toBe('replace');
  });

  it('asks again when a confirmed target changes before upload', async () => {
    const one = item(1, 'cover.png', { status: 'conflict', conflict_id: 82, replaceable: true });
    fetchMock
      .mockResolvedValueOnce(Response.json(batch(one)))
      .mockResolvedValueOnce(Response.json(batch({ ...one, conflict_id: 93 })));
    open();
    await choose(art('cover.png'));
    await submit();
    fireEvent.change(get('#bulk-items select'), { target: { value: 'replace' } });
    get('#bulk-send').click();
    await idle();
    expect(get('#bulk-items select')).toHaveValue('');
    expect(get('#bulk-items select')).toHaveTextContent('Add version to #93');
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it('counts public duplicates and sends a separate, explicit tagging request', async () => {
    const match = item(1, 'same.gif', { status: 'duplicate', image_id: 42, can_tag: true, public: true });
    fetchMock
      .mockResolvedValueOnce(Response.json(batch(match)))
      .mockResolvedValueOnce(Response.json(batch(match)))
      .mockResolvedValueOnce(Response.json({ ...match, status: 'tagged' }));
    open();
    await choose(art('same.gif'));
    await submit();
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(get('#bulk-tag-matches')).toHaveTextContent('1 existing image (1 public)');
    get('#bulk-tag-matches').click();
    await idle();
    const [url, post] = fetchMock.mock.calls[2];
    expect(url).toBe(`${api}/74/1/tag`);
    expect(JSON.parse(String(post!.body))).toEqual({ image_id: 42, public: true });
    expect(get('#bulk-tag-matches')).not.toBeVisible();
  });

  it('checks server progress instead of repeating an uncertain write', async () => {
    const pending = item(1, 'cover.png');
    fetchMock
      .mockResolvedValueOnce(Response.json(batch(pending)))
      .mockRejectedValueOnce(new TypeError('Timeout'))
      .mockResolvedValueOnce(Response.json(batch({ ...pending, status: 'ready', image_id: 91 })));
    open();
    await choose(art('cover.png'));
    await submit();
    expect(fetchMock.mock.calls.map(([, init]) => init?.method)).toEqual(['POST', 'POST', 'GET']);
    expect(get('#bulk-items')).toHaveTextContent('Imported');
    expect(get('#bulk-send')).not.toBeVisible();
  });

  it('resumes a 300-file batch twice, including a failed replacement, without repeating accepted files', async () => {
    const files = Array.from({ length: 300 }, (_, i) => art(`file-${i}.webp`));
    const items = files.map(({ name }, i) => item(i + 1, name));
    for (const entry of items.slice(0, 184)) entry.status = 'ready';
    for (const entry of items.slice(184, 196)) entry.status = 'processing';
    for (const entry of items.slice(196, 200)) entry.status = 'failed';
    items[196].choice = 'replace';
    const posts: number[] = [];
    fetchMock.mockImplementation(async (input, options) => {
      if (options?.method === 'GET') return Response.json(batch(...items));
      const id = Number(String(input).split('/').pop());
      posts.push(id);
      items[id - 1].status = 'ready';
      return Response.json(items[id - 1]);
    });
    open({ saved: true });
    await idle();
    await choose(...files);
    expect(get('#bulk-send')).toHaveTextContent('Import 104 privately');
    get('#bulk-send').click();
    await idle();
    expect(posts).toEqual(Array.from({ length: 104 }, (_, i) => i + 197));
    items.forEach(entry => {
      entry.status = 'ready';
    });
    get('#bulk-refresh').click();
    await idle();
    open({ saved: true });
    await idle();
    expect(get('#bulk-send')).not.toBeVisible();
    expect(get('#bulk-summary')).toHaveTextContent('300 of 300 complete');
    expect(posts).toHaveLength(104);
  });

  it('uses the image page target when adding a version to an older upload', async () => {
    const one = item(1, 'cover.png', { status: 'conflict', name: 'image-42', conflict_id: 42, replaceable: true });
    fetchMock
      .mockResolvedValueOnce(Response.json(batch(one)))
      .mockResolvedValueOnce(Response.json(batch({ ...one, choice: 'replace', target_id: 42 })))
      .mockResolvedValueOnce(Response.json({ ...one, status: 'ready', image_id: 100, conflict_id: null }));
    open({ target: 42 });
    await choose(art('cover.png'));
    await submit();
    const [[, create], , [, upload]] = fetchMock.mock.calls;
    expect(JSON.parse(String(create!.body)).items[0]).toMatchObject({ target_id: 42, name: 'image-42' });
    expect((upload!.body as FormData).get('target_id')).toBe('42');
    expect(get('#bulk-items a')).toHaveTextContent('#100');
  });

  it('honors a rate limit before retrying', async () => {
    vi.useFakeTimers();
    fetchMock
      .mockResolvedValueOnce(Response.json({}, { status: 429 }))
      .mockResolvedValueOnce(Response.json({ id: 74 }));
    const result = request(api);
    await vi.advanceTimersByTimeAsync(4999);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(1);
    expect(await result).toEqual({ id: 74 });
  });
});
