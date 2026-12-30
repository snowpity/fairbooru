import { fireEvent, waitFor } from '@testing-library/dom';
import { vi } from 'vitest';

vi.mock('../fp', () => ({ setSesCookie: vi.fn() }));

describe('Fairbooru volunteer links', () => {
  let form: HTMLFormElement;
  let button: HTMLButtonElement;
  let token: HTMLInputElement;
  let password: HTMLInputElement;
  let confirmation: HTMLInputElement;

  beforeEach(() => {
    vi.resetModules();
    document.body.innerHTML = `
      <form>
        <input type="hidden" id="volunteer_token">
        <p id="archive-link-error" hidden></p>
        <input type="password" id="volunteer_password" required minlength="12" maxlength="72">
        <input type="password" id="volunteer_password_confirmation" required minlength="12" maxlength="72">
        <button type="submit">Accept invitation</button>
      </form>`;
    form = document.forms[0];
    button = form.querySelector('button')!;
    token = form.querySelector('#volunteer_token')!;
    password = form.querySelector('#volunteer_password')!;
    confirmation = form.querySelector('#volunteer_password_confirmation')!;
  });

  afterEach(() => {
    document.body.innerHTML = '';
    history.replaceState(null, '', '/');
  });

  it('moves the invitation secret into the form without submitting it or retaining it in the URL', async () => {
    const secret = 'a'.repeat(43);
    history.replaceState(null, '', `/archive/invitations/accept#${secret}`);
    await vi.importActual('../archive');
    expect(window.location.pathname).toBe('/archive/invitations/accept');
    expect(window.location.hash).toBe('');
    expect(token.value).toBe(secret);
    expect(button.disabled).toBe(false);
  });

  it('disables the form when the link is incomplete', async () => {
    history.replaceState(null, '', '/password/reset#partial');
    await vi.importActual('../archive');
    expect(token.value).toBe('');
    expect(button.disabled).toBe(true);
    expect(document.getElementById('archive-link-error')?.hidden).toBe(false);
  });

  it('reports a mismatch immediately and clears it when either password changes', async () => {
    token.value = 'a'.repeat(43);
    form.insertAdjacentHTML('afterbegin', '<p id="volunteer-error" role="alert">Previous error</p>');
    await vi.importActual('../archive');
    expect(form.querySelector('#volunteer-error')).not.toBeNull();
    password.value = 'test-password';
    confirmation.value = 'other-password';
    const report = vi.spyOn(form, 'reportValidity');

    for (const field of [password, confirmation]) {
      expect(fireEvent.submit(form)).toBe(false);
      expect(form.querySelector('#volunteer-error')).toBeNull();
      expect(confirmation.validationMessage).toContain('passwords do not match');
      expect(button.textContent).toBe('Accept invitation');
      expect(button.disabled).toBe(false);
      fireEvent.input(field);
      expect(confirmation.validity.valid).toBe(true);
    }
    expect(report).toHaveBeenCalledTimes(2);
  });

  it('blocks over 72 UTF-8 bytes and accepts a password manager correction without an input event', async () => {
    token.value = 'a'.repeat(43);
    await vi.importActual('../archive');
    password.value = confirmation.value = `${'é'.repeat(36)}a`;
    expect(fireEvent.submit(form)).toBe(false);
    expect(password.validationMessage).toContain('72 bytes');
    expect(button.disabled).toBe(false);

    password.value = confirmation.value = 'é'.repeat(36);
    // Observe the submit event after browser validation without navigating.
    const submit = vi.fn((event: Event) => event.preventDefault());
    form.addEventListener('submit', submit);
    fireEvent.click(button);
    expect(submit).toHaveBeenCalledOnce();
    expect(button.textContent).toBe('Checking…');
    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
  });

  it.each([
    ['/invitations/accept', 'Accept invitation'],
    ['/password/reset', 'Save password'],
  ])('shows progress only after validation and restores %s on back navigation', async (path, label) => {
    // A validation retry already has its token in the form and no URL fragment.
    history.replaceState(null, '', path);
    token.value = 'a'.repeat(43);
    button.textContent = label;
    await vi.importActual('../archive');

    fireEvent.click(button);
    expect(button.textContent).toBe(label);
    expect(button.disabled).toBe(false);

    password.value = confirmation.value = 'test-password';
    expect(fireEvent.submit(form)).toBe(true);
    expect(button.getAttribute('aria-live')).toBe('polite');
    expect(button.textContent).toBe('Checking…');
    expect(fireEvent.submit(form)).toBe(false);
    await waitFor(() => expect(button.disabled).toBe(true));

    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
    expect(button.disabled).toBe(false);
    expect(button.textContent).toBe(label);
    expect(token.value).toBe('a'.repeat(43));
    expect(fireEvent.submit(form)).toBe(true);
    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
  });
});

describe('Booru import review', () => {
  beforeEach(() => {
    vi.resetModules();
    document.body.innerHTML = `<section class="mf-import-review"><form>
      <div class="mf-import-tags"><span class="mf-tag" data-tag-category="rating"><span>safe</span></span></div>
      <textarea name="import[tag_input]">safe, moon, poster</textarea>
      <button type="submit">Submit privately</button>
    </form></section>`;
  });

  afterEach(() => {
    document.body.innerHTML = '';
  });

  it('keeps edited tags as plain text and prevents repeated submissions', async () => {
    await vi.importActual('../archive');
    const form = document.forms[0];
    const text = form.querySelector('textarea')!;
    fireEvent.input(text, { target: { value: 'SAFE, oc:moon, artist:sample, <img>, safe' } });
    expect(Array.from(form.querySelectorAll<HTMLElement>('.mf-tag'), chip => chip.dataset.tagCategory)).toEqual([
      'rating',
      'oc',
      'origin',
      'general',
    ]);
    expect(form.querySelector('img')).toBeNull();
    expect(form.querySelector('.mf-import-tags')?.textContent).toContain('<img>');
    expect(fireEvent.submit(form)).toBe(true);
    expect(fireEvent.submit(form)).toBe(false);
    expect(form.querySelector('button')!.textContent).toBe('Submitting…');
    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
    expect(form.querySelector('button')!.textContent).toBe('Submit privately');
  });
});

describe('Artwork publication', () => {
  beforeEach(() => {
    vi.resetModules();
  });

  afterEach(() => {
    document.body.innerHTML = '';
  });

  it.each(['image', 'import'])('requires fresh confirmation each time on the %s form', async source => {
    document.body.innerHTML = `<section class="mf-upload mf-import-review"><form>
      ${source === 'image' ? '<input type="file">' : '<textarea name="import[tag_input]"></textarea>'}
      <fieldset class="mf-choices">
        <input type="radio" name="visibility" value="private" checked>
        <input type="radio" name="visibility" value="public">
        <label class="mf-consent"><input type="checkbox"></label>
      </fieldset>
      <button type="submit"><span>Submit privately</span><span>Publish artwork</span></button>
    </form></section>`;
    await vi.importActual('../archive');
    const form = document.forms[0];
    const [privateOption, publicOption, confirm] = form.querySelectorAll<HTMLInputElement>('fieldset input');
    expect(form.checkValidity()).toBe(true);
    fireEvent.click(publicOption);
    expect(form.checkValidity()).toBe(false);
    fireEvent.click(confirm);
    expect(form.checkValidity()).toBe(true);
    if (source === 'image') fireEvent.change(form.querySelector('input[type="file"]')!);
    else fireEvent.input(form.querySelector('textarea')!);
    expect(confirm.checked).toBe(false);
    expect(form.checkValidity()).toBe(false);
    fireEvent.click(confirm);
    fireEvent.click(privateOption);
    expect(confirm.checked).toBe(false);
    fireEvent.click(publicOption);
    expect(form.checkValidity()).toBe(false);
    fireEvent.click(confirm);
    expect(fireEvent.submit(form)).toBe(true);
    expect(fireEvent.submit(form)).toBe(false);
    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
    expect(privateOption.checked).toBe(true);
    expect(confirm.checked).toBe(false);
    expect(confirm.required).toBe(false);
    expect(form.querySelectorAll('button span')).toHaveLength(2);
  });

  it('asks for consent on Publish in Actions and clears it on a change', async () => {
    document.body.innerHTML = `<form>
      <select id="change_action"><option value="publish">Publish</option><option value="unpublish">Unpublish</option></select>
      <input type="number" id="change_id">
      <label class="mf-confirm-action"><input type="checkbox"></label>
    </form>`;
    await vi.importActual('../archive');
    const confirm = document.querySelector<HTMLInputElement>('.mf-confirm-action input')!;
    expect(confirm.required).toBe(true);
    fireEvent.click(confirm);
    fireEvent.input(document.querySelector('#change_id')!);
    expect(confirm.checked).toBe(false);
    fireEvent.click(confirm);
    fireEvent.change(document.querySelector('select')!, { target: { value: 'unpublish' } });
    expect(confirm.checked).toBe(false);
    expect(confirm.required).toBe(false);
  });
});

describe('Archive account menu', () => {
  beforeEach(() => {
    vi.resetModules();
    document.body.innerHTML = `
      <details class="mf-account"><summary>Account</summary><button>Sign out</button></details>`;
  });

  afterEach(() => {
    document.body.innerHTML = '';
  });

  it('closes the account menu on Escape and outside clicks', async () => {
    await vi.importActual('../archive');
    const menu = document.querySelector('details')!;
    menu.open = true;
    fireEvent.keyDown(menu, { key: 'Escape' });
    expect(menu.open).toBe(false);
    expect(document.activeElement).toBe(menu.querySelector('summary'));
    menu.open = true;
    fireEvent.click(document.body);
    expect(menu.open).toBe(false);
  });
});
