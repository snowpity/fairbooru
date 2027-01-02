function positiveId(value: string) {
  return /^[1-9][0-9]{0,9}$/.test(value) && Number(value) <= 2147483647;
}

// Use stdin for the header so the expanded key stays out of curl's argument list.
const previewCurl = 'printf \'Authorization: Bearer %s\\n\' "$FAIRBOORU_API_KEY" | curl -fsS -H @-';

function startBuilder(portal: HTMLElement) {
  const builder = portal.querySelector<HTMLElement>('#request-builder')!;
  const tag = builder.querySelector<HTMLInputElement>('#batch-tag')!;
  const reference = builder.querySelector<HTMLInputElement>('#asset-reference')!;
  const version = builder.querySelector<HTMLInputElement>('#asset-version')!;
  const error = builder.querySelector<HTMLElement>('#request-error')!;
  const requests = builder.querySelector<HTMLElement>('#requests')!;
  const [search, metadata, download] = requests.querySelectorAll('code');

  function update() {
    const preview = Boolean(builder.querySelector('input[value="preview"]:checked'));
    const q = tag.value.trim();
    const ref = reference.value.trim();
    const v = version.value.trim();

    const validName = /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(ref) && /[a-z]/.test(ref) && ref.length <= 120;
    let message = '';
    if (!q || q.includes('fbdev_') || new TextEncoder().encode(q).length > 4096) {
      message = 'Enter a batch tag or search expression up to 4096 bytes. Never enter an API key here.';
    } else if (!validName && !positiveId(ref)) {
      message = 'Use a positive asset ID or a name of up to 120 lowercase letters, digits and single hyphens.';
    } else if (v && !positiveId(v)) {
      message = 'Choose a version from 1 to 2147483647, or leave it blank for the latest version.';
    }

    error.textContent = message;
    error.hidden = !message;
    requests.hidden = Boolean(message);
    if (message) {
      search.textContent = metadata.textContent = download.textContent = '';
      return;
    }

    const api = portal.dataset.root + (preview ? '/api/developer' : '/api/v1');
    const curl = preview ? previewCurl : 'curl -fsS';
    const query = new URLSearchParams({ q, page: '1', per_page: '100' });
    const pin = v ? `?v=${v}` : '';
    const asset = `${api}/assets/${ref}`;
    const images = api + (preview ? '/images' : '/json/search/images');
    search.textContent = `${curl} '${images}?${query}'`;
    metadata.textContent = `${curl} '${asset}${pin}'`;
    download.textContent = `file=$(mktemp) && ${curl} '${asset}/download${pin}' -o "$file" && echo "$file"`;
  }

  builder.addEventListener('input', update);
  update();
  builder.hidden = false;
}

export function startDeveloper(portal: HTMLElement) {
  startBuilder(portal);
  const status = portal.querySelector<HTMLElement>('.mf-copy-status')!;
  let timeout: number;
  function announce(message: string) {
    status.textContent = message;
    window.clearTimeout(timeout);
    timeout = window.setTimeout(() => {
      status.textContent = '';
    }, 3000);
  }

  // Only examples are copyable. The one-time personal key is outside these blocks.
  for (const snippet of portal.querySelectorAll('.mf-snippet')) {
    const button = snippet.querySelector('button')!;
    const code = snippet.querySelector('code')!;
    button.hidden = false;
    button.addEventListener('click', async () => {
      if (!code.textContent) return;
      try {
        await navigator.clipboard.writeText(code.textContent);
        announce('Copied to clipboard');
      } catch {
        window.getSelection()?.selectAllChildren(code);
        announce('Copy the selected text manually');
      }
    });
  }
}
