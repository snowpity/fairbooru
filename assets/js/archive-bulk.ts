import { BatchError, request, type Batch, type Item } from './archive-batches';
import { assetName, droppedFiles, identify, maxFileMiB, uploadName } from './archive-files';

function element<K extends keyof HTMLElementTagNameMap>(tag: K, text?: string, style?: string) {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (style) node.className = style;
  return node;
}

const labels = {
  pending: 'Waiting',
  processing: 'Processing',
  ready: 'Imported',
  failed: 'Failed',
  duplicate: 'Already uploaded',
  tagged: 'Tag applied',
  conflict: 'Name in use',
};

function waiting(item: Item) {
  return ['pending', 'conflict', 'failed'].includes(item.status);
}

function duplicates(batch: Batch) {
  return batch.items.filter(item => item.status === 'duplicate' && item.can_tag);
}

export function startBulk(root: HTMLElement) {
  const path = root.dataset.path!;
  const api = `${path}/batches`;
  const target = Number(root.dataset.target) || undefined;
  const find = <T extends HTMLElement>(selector: string) => root.querySelector<T>(selector)!;
  const form = find<HTMLFormElement>('#bulk-form');
  const fields = find<HTMLFieldSetElement>('fieldset');
  const drop = find('#bulk-drop');
  const tag = find<HTMLInputElement>('#bulk-tag');
  const rating = find<HTMLSelectElement>('#bulk-rating');
  // The template renderer may omit an empty value attribute on the placeholder.
  rating.options[0].value = '';
  const permission = find<HTMLInputElement>('#bulk-permission');
  const send = find<HTMLButtonElement>('#bulk-send');
  const applyTag = find<HTMLButtonElement>('#bulk-tag-matches');
  const refresh = find<HTMLButtonElement>('#bulk-refresh');
  const list = find('#bulk-items');
  const alert = find('#bulk-alert');
  const summary = find('#bulk-summary');
  const hint = find('#bulk-hint');
  const files = new Map<string, File>();
  const drafts = new Map<string, { name: HTMLInputElement; override: HTMLSelectElement }>();
  const decisions = new Map<number, { target: number; choice: string }>();
  // A rejected write can leave the server receipt pending with no error on subsequent polls.
  const failures = new Map<number, { status: Item['status']; message: string }>();
  const rows = new Map<number, HTMLLIElement>();
  let batch: Batch | undefined;
  let poll: ReturnType<typeof setTimeout> | undefined;
  let active = false;

  function error(message: string) {
    alert.textContent = message;
    alert.hidden = !message;
  }

  function progress(message: string) {
    summary.textContent = message;
  }

  function updateDraft() {
    permission.checked = false;
    const count = files.size;
    send.disabled = !count;
    hint.hidden = count === 0 || Boolean(target);
    hint.textContent =
      'Review permanent asset names before import. Only these names are shared. Leave a rating on “Use batch” to follow the batch rating.';
    progress(count ? count + (count === 1 ? ' file selected' : ' files selected') : '');
    const seen = new Set<string>();
    for (const { name } of drafts.values()) {
      name.setCustomValidity(
        seen.has(name.value) ? 'Two different files have this name. Rename one or remove it.' : '',
      );
      seen.add(name.value);
    }
  }

  function addDraft(file: File, digest: string) {
    const row = element('li');
    const name = element('input', '', 'input');
    name.value = root.dataset.name || assetName(file.name, digest);
    name.readOnly = Boolean(target);
    name.required = true;
    name.maxLength = 120;
    name.pattern = '(?!image-[0-9]+$)(?=.*[a-z])[a-z0-9]+(-[a-z0-9]+)*';
    name.title =
      'Use lowercase letters, numbers and single hyphens. Include at least one letter. Names like image-123 are reserved.';
    name.setAttribute('aria-label', `Asset name for ${file.name}`);
    name.addEventListener('input', updateDraft);
    const override = rating.cloneNode(true) as HTMLSelectElement;
    override.removeAttribute('id');
    override.required = false;
    override.options[0].text = 'Use batch';
    override.options[0].value = '';
    override.value = '';
    override.hidden = Boolean(target);
    override.setAttribute('aria-label', `Rating for ${file.name}`);
    const remove = element('button', 'Remove', 'button button--link');
    remove.type = 'button';
    remove.setAttribute('aria-label', `Remove ${file.name}`);
    remove.addEventListener('click', () => {
      files.delete(digest);
      drafts.delete(digest);
      row.remove();
      updateDraft();
    });
    row.append(element('span', file.name), name, override, remove);
    list.append(row);
    drafts.set(digest, { name, override });
  }

  function actionFor(item: Item) {
    // Processing retries use the server's original receipt, including the version's target.
    if (item.status === 'failed') return 'new';
    if (item.status === 'conflict' && !item.conflict_id) return '';
    if (item.conflict_id) {
      const decision = decisions.get(item.id);
      if (decision && (decision.target !== item.conflict_id || (decision.choice === 'replace' && !item.replaceable))) {
        decisions.delete(item.id);
        return '';
      }
      if (decision) return decision.choice;
      if (item.choice === 'new') return 'new';
      if (item.replaceable && item.target_id === item.conflict_id && item.choice === 'replace') return 'replace';
      return '';
    }
    if (item.choice === 'new') return 'new';
    return item.choice === 'replace' || decisions.has(item.id) || target ? '' : 'new';
  }

  function showItem(item: Item, message?: string) {
    const row = rows.get(item.id) ?? element('li');
    if (!rows.has(item.id)) {
      list.append(row);
      rows.set(item.id, row);
    }
    if (failures.get(item.id)?.status !== item.status) failures.delete(item.id);
    const issue = failures.get(item.id)?.message || item.error;
    const status = element('span', message || issue || labels[item.status], 'mf-bulk-status');
    row.dataset.status = failures.has(item.id) ? 'failed' : item.status;
    row.replaceChildren(element('strong', item.name), element('span', item.rating), status);
    const imageId = item.conflict_id || item.image_id;
    if (imageId) {
      const link = element('a', `#${imageId}`);
      link.href = path.replace(/\/bulk$/, `/${imageId}`);
      link.target = '_blank';
      link.rel = 'noopener';
      row.append(link);
    }
    if (!waiting(item) || message) return;
    if (!files.has(item.digest) && !issue) status.textContent = 'Choose original file';
    if (item.conflict_id) {
      const choice = element('select', '', 'input');
      choice.setAttribute('aria-label', `Name conflict for ${item.name}`);
      choice.add(new Option('Leave pending', ''));
      choice.add(new Option('Keep both (new name)', 'new'));
      if (item.replaceable) choice.add(new Option(`Add version to #${item.conflict_id}`, 'replace'));
      choice.value = actionFor(item);
      choice.addEventListener('change', () => {
        decisions.set(item.id, { target: item.conflict_id!, choice: choice.value });
        updateSaved();
      });
      row.append(choice);
    }
  }

  function updateSaved() {
    if (!batch) return;
    const waitingItems = batch.items.filter(waiting);
    const missing = waitingItems.filter(item => !files.has(item.digest)).length;
    const processing = batch.items.filter(item => item.status === 'processing').length;
    const eligible = duplicates(batch);
    const visible = eligible.filter(item => item.public).length;
    const ready = waitingItems.filter(item => files.has(item.digest) && actionFor(item)).length;
    const failed = batch.items.filter(item => item.status === 'failed' || failures.has(item.id)).length;
    const pending = waitingItems.filter(item => item.status !== 'failed' && !failures.has(item.id)).length;
    const complete = batch.items.length - pending - processing - failed;
    progress(
      `${complete} of ${batch.items.length} complete · ${processing} processing · ${pending} pending · ${failed} failed`,
    );
    hint.hidden = !waitingItems.length;
    hint.textContent = [
      missing
        ? `Choose the original folder or the ${missing} missing ${missing === 1 ? 'file' : 'files'} to resume.`
        : '',
      waitingItems.some(item => item.conflict_id)
        ? 'Keep both creates a separate asset. Add version keeps the same asset ID. Leave pending skips this file for now.'
        : '',
      ready ? 'Keep this tab open until uploads finish. Processing can continue in the background.' : '',
    ].join(' ');
    drop.hidden = !missing;
    send.hidden = !waitingItems.length;
    send.disabled = !ready;
    send.textContent = ready ? `Import ${ready} privately` : 'Continue import';
    applyTag.hidden = !eligible.length;
    applyTag.textContent = `Apply “${batch.tag}” to ${eligible.length} existing ${eligible.length === 1 ? 'image' : 'images'} (${visible} public)`;
    refresh.hidden = false;
  }

  function display(current: Batch) {
    const previous = batch;
    batch = current;
    if (!previous) {
      list.replaceChildren();
      drafts.clear();
      tag.value = current.tag;
      rating.value = current.rating;
      tag.disabled = rating.disabled = permission.disabled = true;
      permission.parentElement!.hidden = true;
      history.replaceState(null, '', `${path}?batch=${encodeURIComponent(current.id)}`);
    }
    // Keep focus on unaffected rows when polling.
    for (const [index, item] of current.items.entries()) {
      if (JSON.stringify(item) !== JSON.stringify(previous?.items[index])) showItem(item);
    }
    updateSaved();
  }

  async function sync(id = batch!.id) {
    display(await request<Batch>(`${api}/${encodeURIComponent(id)}`));
  }

  async function saveChoices(current: Batch) {
    const items = current.items
      .filter(item => waiting(item) && item.conflict_id && actionFor(item) && decisions.has(item.id))
      .map(item => {
        const choice = actionFor(item);
        return {
          id: item.id,
          name: item.name,
          choice,
          target_id: choice === 'replace' ? item.conflict_id : undefined,
        };
      });
    if (items.length === 0) return;
    const saved = await request<Batch>(`${api}/${encodeURIComponent(current.id)}/choices`, JSON.stringify({ items }));
    for (const item of items) decisions.delete(item.id);
    display(saved);
  }

  async function run(job: () => Promise<void>) {
    if (active) return;
    active = true;
    clearTimeout(poll);
    fields.disabled = refresh.disabled = true;
    error('');
    try {
      await job();
    } catch (failure) {
      if (batch) updateSaved();
      error(
        failure instanceof Error ? failure.message : 'Unable to read the batch. Check your connection and try again.',
      );
    } finally {
      active = false;
      fields.disabled = refresh.disabled = false;
      if (batch?.items.some(item => item.status === 'processing') && alert.hidden) {
        poll = setTimeout(() => run(() => sync()), 5000);
      }
    }
  }

  async function select(selection: Promise<File[]> | File[]) {
    const chosen = await selection;
    const { unique, repeats, skipped } = await identify(chosen, Boolean(target), progress);
    const notes: string[] = [];
    if (skipped.length) {
      notes.push(
        `Skipped ${skipped.slice(0, 5).join(', ')}. Choose supported, nonempty files up to ${maxFileMiB} MiB each.`,
      );
    }
    let repeated = repeats;
    const unmatched: string[] = [];
    for (const [digest, file] of unique) {
      if (files.has(digest)) {
        repeated++;
        continue;
      }
      if (batch) {
        const item = batch.items.find(entry => entry.digest === digest);
        if (!item) {
          unmatched.push(file.name);
        } else if (waiting(item)) {
          files.set(digest, file);
          showItem(item);
        }
      } else {
        if (files.size >= (target ? 1 : 1000)) {
          notes.push('The selection is full. Add remaining files in a new batch.');
          break;
        }
        files.set(digest, file);
        addDraft(file, digest);
      }
    }
    if (batch) updateSaved();
    else updateDraft();
    if (unmatched.length) {
      notes.push(
        `${unmatched.length} new or changed ${unmatched.length === 1 ? 'file' : 'files'} skipped. Start a new batch to import ${unmatched.slice(0, 5).join(', ')}.`,
      );
    }
    if (repeated) notes.push(`${repeated} identical ${repeated === 1 ? 'copy' : 'copies'} skipped.`);
    if (!chosen.length) notes.push('No files found. Try the file or folder picker.');
    error(notes.join(' '));
  }

  async function save() {
    progress('Saving batch…');
    const items = Array.from(drafts, ([digest, { name, override }]) => ({
      digest,
      name: name.value,
      rating: override.value || rating.value,
      target_id: target,
    }));
    const body = JSON.stringify({ tag: tag.value.trim(), rating: rating.value, permission: permission.checked, items });
    try {
      const current = await request<Batch>(api, body);
      if (target) {
        const [item] = current.items;
        if (item.conflict_id === target && item.replaceable) decisions.set(item.id, { target, choice: 'replace' });
      }
      display(current);
    } catch (failure) {
      updateDraft();
      if (failure instanceof BatchError && failure.status < 500) throw failure;
      throw new Error(
        'Could not confirm that the batch was saved. Reload and check saved batches before starting again.',
      );
    }
  }

  async function transfer(apply: boolean) {
    if (batch) {
      const previous = duplicates(batch);
      await sync();
      if (apply && JSON.stringify(previous) !== JSON.stringify(duplicates(batch))) {
        throw new Error('Matches changed. Review them before applying the shared tag.');
      }
    } else {
      await save();
    }
    if (!apply) await saveChoices(batch!);
    const current = batch!;
    const selected = apply
      ? duplicates(current)
      : current.items.filter(item => waiting(item) && files.has(item.digest) && actionFor(item));
    for (const [i, item] of selected.entries()) {
      const url = `${api}/${encodeURIComponent(current.id)}/${item.id}`;
      const body = new FormData();
      if (!apply) {
        const file = files.get(item.digest)!;
        const choice = actionFor(item);
        body.append('file', file, uploadName(file));
        body.append('name', item.name);
        body.append('choice', choice);
        if (choice === 'replace') body.append('target_id', String(item.conflict_id));
      }
      const action = apply ? 'Tagging' : 'Uploading';
      progress(`${action} ${i + 1} of ${selected.length} · ${item.name}`);
      failures.delete(item.id);
      showItem(item, `${action}…`);
      try {
        const result = await request<Item>(
          apply ? `${url}/tag` : url,
          apply ? JSON.stringify({ image_id: item.image_id, public: item.public }) : body,
        );
        current.items[current.items.indexOf(item)] = result;
        decisions.delete(item.id);
        showItem(result);
      } catch (failure) {
        if (failure instanceof BatchError && failure.status < 500) {
          failures.set(item.id, { status: item.status, message: failure.message });
          showItem(item);
          if (![400, 409, 413, 422].includes(failure.status)) throw failure;
          continue;
        }
        showItem(item);
        await sync();
        throw new Error('Connection interrupted. Progress refreshed. Continue with remaining files.');
      }
    }
    updateSaved();
  }

  function picker(button: string, input: string) {
    const field = find<HTMLInputElement>(input);
    find(button).addEventListener('click', () => field.click());
    field.addEventListener('change', () => {
      const selected = Array.from(field.files || []);
      field.value = '';
      if (selected.length) run(() => select(selected));
    });
  }
  picker('#bulk-pick', '#bulk-files');
  if (!target) picker('#bulk-pick-folder', '#bulk-folder');
  drop.addEventListener('dragover', event => {
    event.preventDefault();
    if (!active) drop.classList.add('mf-dragover');
  });
  drop.addEventListener('dragleave', () => drop.classList.remove('mf-dragover'));
  drop.addEventListener('drop', event => {
    event.preventDefault();
    drop.classList.remove('mf-dragover');
    if (event.dataTransfer) run(() => select(droppedFiles(event.dataTransfer!)));
  });
  form.addEventListener('submit', event => {
    event.preventDefault();
    if (!send.disabled && !send.hidden) run(() => transfer(false));
  });
  applyTag.addEventListener('click', () => run(() => transfer(true)));
  refresh.addEventListener('click', () => run(() => sync()));

  updateDraft();
  const saved = new URLSearchParams(location.search).get('batch');
  if (saved && /^[a-z0-9-]+$/i.test(saved) && !target) run(() => sync(saved));
  else fields.disabled = false;
}
